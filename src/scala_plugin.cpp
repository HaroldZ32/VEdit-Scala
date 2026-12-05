#include "project_run.h"
#include "picojson.h"

#include <unistd.h>

#include <functional>
#include <iostream>
#include <utility>

namespace {

namespace fs = std::filesystem;
using picojson::array;
using picojson::object;
using picojson::value;
using vedit::scala::ProjectKind;

constexpr std::size_t MaxFrameSize = 1'048'576;

enum class RunState { Idle, Preparing, CancelPreparing, Launching, CancelLaunching, Running, Stopping };

const value &field(const value &json, const char *key)
{
    static const value missing;
    return json.is<object>() ? json.get(key) : missing;
}

std::string text(const value &json, const char *key)
{
    const auto &item = field(json, key);
    return item.is<std::string>() ? item.get<std::string>() : std::string{};
}

void send(object message)
{
    message.emplace("jsonrpc", value("2.0"));
    std::cout << value(std::move(message)).serialize() << '\n' << std::flush;
}

void reply(const value &id, value result = {})
{
    send({{"id", id}, {"result", std::move(result)}});
}

void error(const value &id, double code, const char *message)
{
    send({{"id", id}, {"error", value(object{{"code", value(code)}, {"message", value(message)}})}});
}

class ScalaPlugin {
public:
    bool receive(const value &frame)
    {
        if (text(frame, "jsonrpc") != "2.0") {
            return true;
        }
        const auto &id = field(frame, "id");
        const auto method = text(frame, "method");
        const auto &params = field(frame, "params");
        if (method.empty()) {
            if (id.is<std::string>()) {
                auto callback = pending_.extract(id.get<std::string>());
                if (!callback.empty()) {
                    callback.mapped()(field(frame, "error").is<picojson::null>(), field(frame, "result"));
                }
            }
        } else if (!id.is<picojson::null>()) {
            if (method == "initialize") {
                initialize(id, params);
            } else if (method == "shutdown") {
                reply(id);
                return false;
            } else {
                error(id, -32601, "Unknown method");
            }
        } else if (active_) {
            if (method == "command.invoked") {
                const auto command = text(params, "id");
                if (command == "run") {
                    run();
                } else if (command == "stop") {
                    stop();
                }
            } else if (method == "tool.exited") {
                exited(params);
            }
        }
        return true;
    }

private:
    using Callback = std::function<void(bool, const value &)>;

    void request(const char *method, object params, Callback callback = {})
    {
        auto id = "scala-" + std::to_string(++sequence_);
        if (callback) {
            pending_.emplace(id, std::move(callback));
        }
        send({{"method", value(method)}, {"id", value(std::move(id))}, {"params", value(std::move(params))}});
    }

    void registerCommand(const char *id, const char *title, Callback ready)
    {
        request("command.register", {{"id", value(id)}, {"title", value(title)}}, std::move(ready));
    }

    void initialize(const value &id, const value &params)
    {
        const auto &version = field(params, "protocolVersion");
        const fs::path root(text(params, "pluginRoot"));
        if (!root_.empty() || !root.is_absolute() || !version.is<double>() || version.get<double>() != 1) {
            error(id, -32602, "Expected protocol v1 and an absolute plugin root at initialization");
            return;
        }
        root_ = root;
        registerCommand("run", "&Run Scala Project", [this, id](bool ok, const value &) {
            if (!ok) {
                error(id, -32603, "Could not register Run Scala Project");
                return;
            }
            registerCommand("stop", "&Stop Scala Run", [this, id](bool registered, const value &) {
                if (!registered) {
                    error(id, -32603, "Could not register Stop Scala Run");
                    return;
                }
                active_ = true;
                reply(id, value(object{{"protocolVersion", value(1.0)}}));
            });
        });
    }

    void output(const std::string &message)
    {
        request("output.append", {{"text", value("\n[scala] " + message + "\n")}});
    }

    void run()
    {
        if (state_ != RunState::Idle) {
            output("A Scala run is already active. Stop it first.");
            return;
        }
        state_ = RunState::Preparing;
        request("editor.context", {}, [this](bool ok, const value &result) {
            if (!continuePreparing()) {
                return;
            }
            const fs::path project(text(result, "projectRoot"));
            std::error_code status;
            if (!ok || !project.is_absolute() || !fs::is_directory(project, status)) {
                state_ = RunState::Idle;
                output("Open a project folder before running Scala.");
                return;
            }
            switch (vedit::scala::projectKind(project)) {
            case ProjectKind::Sbt:
                requestProfiles(project);
                break;
            case ProjectKind::ScalaCli:
                launch(project, vedit::scala::scalaCliRun(project));
                break;
            case ProjectKind::Unknown:
                state_ = RunState::Idle;
                output("No Scala project here. Add build.sbt, project.scala or a Scala source file.");
                break;
            }
        });
    }

    bool continuePreparing()
    {
        if (state_ == RunState::CancelPreparing) {
            state_ = RunState::Idle;
            output("Scala run cancelled.");
            return false;
        }
        return state_ == RunState::Preparing;
    }

    void requestProfiles(const fs::path &project)
    {
        request("resource.list", {{"key", value("scala.profile")}},
                [this, project](bool ok, const value &result) {
            if (!continuePreparing()) {
                return;
            }
            const auto &resources = field(result, "resources");
            if (!ok || !resources.is<array>()) {
                state_ = RunState::Idle;
                output("Could not discover installed Scala offline profiles.");
                return;
            }
            std::vector<vedit::scala::Profile> profiles;
            for (const auto &entry : resources.get<array>()) {
                const auto path = text(entry, "path");
                if (!path.empty()) {
                    if (auto profile = vedit::scala::loadProfile(text(entry, "pluginId"),
                                                                text(entry, "pluginRoot"), path)) {
                        profiles.push_back(std::move(*profile));
                    }
                }
            }
            launch(project, vedit::scala::sbtRun(project, std::move(profiles)));
        });
    }

    void launch(const fs::path &project, const vedit::scala::RunPlan &plan)
    {
        if (!plan.diagnostic.empty()) {
            output(plan.diagnostic);
        }
        if (plan.tool.empty()) {
            state_ = RunState::Idle;
            return;
        }
        const auto program = root_ / "bin" / plan.tool;
        std::error_code status;
        if (!fs::is_regular_file(program, status) || ::access(program.c_str(), X_OK) != 0) {
            state_ = RunState::Idle;
            output("Cannot run: missing executable " + program.string()
                   + ". Install the Scala plugin with its offline payload.");
            return;
        }
        array arguments;
        for (const auto &arg : plan.args) {
            arguments.emplace_back(arg);
        }
        object environment;
        for (const auto &[key, setting] : plan.environment) {
            environment.emplace(key, value(setting));
        }
        output("Running " + plan.tool + " offline.");
        state_ = RunState::Launching;
        request("tool.run", {{"program", value(program.string())}, {"cwd", value(project.string())},
                            {"args", value(std::move(arguments))}, {"env", value(std::move(environment))}},
                [this](bool ok, const value &result) {
            job_ = text(result, "id");
            if (!ok || job_.empty()) {
                state_ = RunState::Idle;
                output("The host rejected the run request.");
                return;
            }
            const bool cancel = state_ == RunState::CancelLaunching;
            state_ = RunState::Running;
            if (cancel) {
                stop();
            }
        });
    }

    void stop()
    {
        switch (state_) {
        case RunState::Idle:
            output("No Scala run is active.");
            return;
        case RunState::Preparing:
            state_ = RunState::CancelPreparing;
            return;
        case RunState::Launching:
            state_ = RunState::CancelLaunching;
            return;
        case RunState::CancelPreparing:
        case RunState::CancelLaunching:
        case RunState::Stopping:
            return;
        case RunState::Running:
            break;
        }
        state_ = RunState::Stopping;
        request("tool.stop", {{"id", value(job_)}}, [this, id = job_](bool ok, const value &) {
            if (job_ != id) {
                return;
            }
            if (ok) {
                output("Cancelling the Scala run.");
            } else {
                state_ = RunState::Running;
                output("The host could not cancel the Scala run.");
            }
        });
    }

    void exited(const value &params)
    {
        if (job_.empty() || job_ != text(params, "id")) {
            return;
        }
        job_.clear();
        state_ = RunState::Idle;
        const auto status = text(params, "status");
        const auto &exitCode = field(params, "exitCode");
        if (status == "exited" && exitCode.is<double>()) {
            output("Run exited with code " + exitCode.serialize() + ".");
        } else if (status == "cancelled") {
            output("Scala run cancelled.");
        } else {
            output("Scala run failed to start or terminated unexpectedly.");
        }
    }

    std::map<std::string, Callback> pending_;
    fs::path root_;
    std::string job_;
    std::size_t sequence_ = 0;
    RunState state_ = RunState::Idle;
    bool active_ = false;
};

} // namespace

int main()
{
    ScalaPlugin plugin;
    for (std::string line; std::getline(std::cin, line);) {
        value frame;
        if (line.size() > MaxFrameSize || !picojson::parse(frame, line).empty() || !frame.is<object>()) {
            std::cerr << "Scala plugin: invalid host frame\n";
            return 1;
        }
        if (!plugin.receive(frame)) {
            break;
        }
    }
}

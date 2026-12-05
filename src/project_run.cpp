#include "project_run.h"

#include <algorithm>
#include <fstream>

namespace vedit::scala {
namespace {

namespace fs = std::filesystem;

bool regularFile(const fs::path &path)
{
    std::error_code error;
    return fs::is_regular_file(path, error);
}

bool containsScala(const fs::path &root)
{
    constexpr int maxDepth = 3;
    constexpr int entryBudget = 2000;
    std::error_code error;
    fs::recursive_directory_iterator current(root, fs::directory_options::skip_permission_denied,
                                             error);
    const fs::recursive_directory_iterator end;
    for (int remaining = entryBudget; !error && current != end && remaining > 0;
         --remaining, current.increment(error)) {
        const fs::path &path = current->path();
        const std::string name = path.filename().string();
        if (current.depth() >= maxDepth || name.starts_with('.') || name == "target"
            || name == "node_modules") {
            current.disable_recursion_pending();
        }
        std::error_code statusError;
        if (!name.starts_with('.') && path.extension() == ".scala"
            && fs::is_regular_file(current->symlink_status(statusError))) {
            return true;
        }
    }
    return false;
}

std::optional<std::string> requestedProfile(const fs::path &project)
{
    const auto marker = project / ".vedit-scala-profile";
    if (!regularFile(marker)) {
        return {};
    }
    std::ifstream file(marker);
    std::string name(130, '\0');
    file.read(name.data(), static_cast<std::streamsize>(name.size()));
    if (!file.eof()) {
        return std::string{};
    }
    name.resize(static_cast<std::size_t>(file.gcount()));
    if (name.ends_with('\n')) {
        name.pop_back();
    }
    if (name.ends_with('\r')) {
        name.pop_back();
    }
    return name;
}

RunPlan offlineRun(std::string tool, std::vector<std::string> args)
{
    return {std::move(tool), std::move(args),
            {{"COURSIER_MODE", "offline"}, {"VEDIT_SCALA_SBT_PROFILE", ""},
             {"VEDIT_SCALA_PROFILE_ROOT", ""}, {"VEDIT_SCALA_PROFILE_DESCRIPTOR", ""}}, {}};
}

RunPlan rejected(std::string diagnostic)
{
    return {{}, {}, {}, std::move(diagnostic)};
}

} // namespace

ProjectKind projectKind(const fs::path &root)
{
    if (regularFile(root / "build.sbt")) {
        return ProjectKind::Sbt;
    }
    if (regularFile(root / "project.scala") || regularFile(root / "scala-cli.conf")
        || containsScala(root)) {
        return ProjectKind::ScalaCli;
    }
    return ProjectKind::Unknown;
}

RunPlan scalaCliRun(const fs::path &root)
{
    return offlineRun("scala-cli", {"run", "--offline", "--server=false", "--jvm", "system",
                                    root.string()});
}

RunPlan sbtRun(const fs::path &root, std::vector<Profile> profiles)
{
    const auto requested = requestedProfile(root);
    if (requested && !validProfileId(*requested)) {
        return rejected(".vedit-scala-profile must contain one provider ID.");
    }
    const auto literals = requested || profiles.empty() ? std::set<std::string>{}
        : sbtStrings(root / "build.sbt");
    std::erase_if(profiles, [&](const Profile &profile) {
        if (requested) {
            return profile.id != *requested;
        }
        return profile.markers.empty() || !std::ranges::all_of(profile.markers, [&](const auto &marker) {
            return literals.contains(marker);
        });
    });
    if (profiles.size() > 1) {
        std::ranges::sort(profiles, {}, &Profile::id);
        std::string diagnostic = "Multiple offline profiles match:";
        for (const auto &profile : profiles) {
            diagnostic += " " + profile.id;
        }
        return rejected(diagnostic + ". Select one in .vedit-scala-profile.");
    }
    auto plan = offlineRun("sbt", {"-Dsbt.offline=true", "run"});
    if (profiles.empty()) {
        return requested ? rejected("No valid active profile for " + *requested
                                    + ". Check its VEdit plugin installation.") : plan;
    }
    const auto &profile = profiles.front();
    plan.environment["VEDIT_SCALA_SBT_PROFILE"] = profile.id;
    plan.environment["VEDIT_SCALA_PROFILE_ROOT"] = profile.root.string();
    plan.environment["VEDIT_SCALA_PROFILE_DESCRIPTOR"] = profile.descriptor.string();
    plan.diagnostic = "Using offline profile " + profile.id + ".";
    return plan;
}

} // namespace vedit::scala

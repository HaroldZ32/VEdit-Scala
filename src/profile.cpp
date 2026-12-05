#include "profile.h"
#include "picojson.h"

#include <unistd.h>

#include <algorithm>
#include <fstream>
#include <iterator>

namespace vedit::scala {
namespace {

namespace fs = std::filesystem;
using picojson::value;

bool word(std::string_view text, std::string_view alphabet)
{
    return !text.empty() && text.find_first_not_of(alphabet) == std::string_view::npos;
}

bool singleLine(std::string_view text)
{
    return std::ranges::none_of(text, [](unsigned char c) { return c < 32 || c == 127; });
}

std::optional<std::string> readFile(const fs::path &path, std::size_t limit)
{
    std::error_code error;
    if (!fs::is_regular_file(path, error)) {
        return {};
    }
    std::ifstream file(path, std::ios::binary);
    std::string text(limit + 1, '\0');
    file.read(text.data(), static_cast<std::streamsize>(text.size()));
    if (!file.eof()) {
        return {};
    }
    text.resize(static_cast<std::size_t>(file.gcount()));
    return text;
}

bool boundedNesting(std::string_view input)
{
    unsigned depth = 0;
    bool inString = false;
    bool escaped = false;
    for (const char c : input) {
        if (inString) {
            if (escaped) {
                escaped = false;
            } else if (c == '\\') {
                escaped = true;
            } else if (c == '"') {
                inString = false;
            }
        } else if (c == '"') {
            inString = true;
        } else if (c == '{' || c == '[') {
            if (++depth > 24) {
                return false;
            }
        } else if (c == '}' || c == ']') {
            if (depth == 0) {
                return false;
            }
            --depth;
        }
    }
    return depth == 0 && !inString;
}

std::optional<value> readObject(const fs::path &path)
{
    const auto text = readFile(path, 8192);
    if (!text || !boundedNesting(*text)) {
        return {};
    }
    value json;
    std::string error;
    const auto end = picojson::parse(json, text->cbegin(), text->cend(), &error);
    if (!error.empty() || !json.is<picojson::object>() ||
        std::ranges::any_of(end, text->cend(), [](char c) {
            return c != ' ' && c != '\t' && c != '\n' && c != '\r';
        })) {
        return {};
    }
    return json;
}

std::string text(const value &object, const std::string &name)
{
    if (!object.is<picojson::object>()) {
        return {};
    }
    const auto &field = object.get(name);
    return field.is<std::string>() ? field.get<std::string>() : std::string{};
}

fs::path contained(const fs::path &root, const fs::path &candidate, bool directory)
{
    std::error_code error;
    const auto path = fs::canonical(candidate, error);
    if (error || !singleLine(path.native()) || path == root) {
        return {};
    }
    const auto matched = std::ranges::mismatch(root, path);
    if (matched.in1 != root.end()) {
        return {};
    }
    const bool correctType = directory ? fs::is_directory(path, error) : fs::is_regular_file(path, error);
    return correctType ? path : fs::path{};
}

fs::path resource(const fs::path &root, const std::string &relative, bool directory = false)
{
    const fs::path path(relative);
    if (relative.empty() || !singleLine(relative) || path.is_absolute() ||
        std::ranges::any_of(path, [](const fs::path &part) {
            return part.empty() || part == "." || part == "..";
        })) {
        return {};
    }
    return contained(root, root / path, directory);
}

fs::path declaredDescriptor(const fs::path &root, std::string_view id)
{
    const auto manifest = readObject(resource(root, "plugin.json"));
    if (!manifest || text(*manifest, "id") != id) {
        return {};
    }
    const auto &contributions = manifest->get("contributions");
    if (!contributions.is<picojson::object>()) {
        return {};
    }
    return resource(root, text(contributions.get("scala"), "profile"));
}

bool tool(Profile &profile, const value &descriptor)
{
    if (!descriptor.contains("tool")) {
        return true;
    }
    const auto &definition = descriptor.get("tool");
    const auto path = resource(profile.root, text(definition, "path"));
    if (path.empty() || ::access(path.c_str(), X_OK) != 0) {
        return false;
    }
    auto variable = text(definition, "environment");
    if (variable.size() > 64 || !word(variable, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") ||
        variable.front() < 'A' || variable.front() > 'Z' || !variable.ends_with("_PATH") ||
        variable.starts_with("LD_") || variable.starts_with("VEDIT_") || variable.starts_with("JAVA_")) {
        return false;
    }
    const auto shape = text(definition, "value");
    if (shape != "file" && shape != "directory") {
        return false;
    }
    profile.toolVariable = std::move(variable);
    profile.toolValue = shape == "file" ? path : path.parent_path();
    return profile.toolValue != profile.root;
}

} // namespace

bool validProfileId(std::string_view id)
{
    return id.size() <= 128 && word(id, "abcdefghijklmnopqrstuvwxyz0123456789-_") &&
           id.front() != '-' && id.front() != '_';
}

std::optional<Profile> loadProfile(std::string_view id, const fs::path &root, const fs::path &descriptor)
{
    std::error_code error;
    Profile profile{};
    profile.id = id;
    profile.root = fs::canonical(root, error);
    if (!validProfileId(id) || error || !singleLine(profile.root.native()) || !fs::is_directory(profile.root)) {
        return {};
    }
    profile.descriptor = descriptor.empty() ? declaredDescriptor(profile.root, id)
                                            : contained(profile.root, descriptor, false);
    const auto json = readObject(profile.descriptor);
    if (!json || text(*json, "id") != id || !json->get("schema").is<double>() ||
        json->get("schema").get<double>() != 1) {
        return {};
    }
    profile.seed = resource(profile.root, text(*json, "seed"), true);
    auto key = readFile(resource(profile.root, text(*json, "cacheKey")), 128);
    if (key && key->ends_with('\n')) {
        key->pop_back();
    }
    if (!key || !word(*key, "abcdefghijklmnopqrstuvwxyz0123456789.-") ||
        key->front() == '.' || key->front() == '-') {
        return {};
    }
    profile.cacheKey = std::move(*key);
    profile.commonFiles = resource(profile.root, text(*json, "commonFiles"));
    profile.example = resource(profile.root, text(*json, "example"), true);
    if (profile.seed.empty() ||
        (json->contains("commonFiles") && profile.commonFiles.empty()) ||
        (json->contains("example") && profile.example.empty()) || !tool(profile, *json)) {
        return {};
    }
    const auto &detect = json->get("detect");
    if (!detect.is<picojson::array>() || detect.get<picojson::array>().size() > 32) {
        return {};
    }
    for (const auto &marker : detect.get<picojson::array>()) {
        if (!marker.is<std::string>()) {
            return {};
        }
        const auto &literal = marker.get<std::string>();
        if (literal.empty() || literal.size() > 256 || !singleLine(literal)) {
            return {};
        }
        profile.markers.push_back(literal);
    }
    return profile;
}

std::set<std::string> sbtStrings(const fs::path &build)
{
    const auto input = readFile(build, 256 * 1024);
    std::set<std::string> result;
    if (!input) {
        return result;
    }
    const std::string_view content(*input);
    std::size_t at = 0;
    while (at < content.size()) {
        const auto rest = content.substr(at);
        if (rest.starts_with("//")) {
            const auto end = content.find('\n', at + 2);
            at = end == std::string_view::npos ? content.size() : end + 1;
        } else if (rest.starts_with("/*")) {
            unsigned depth = 1;
            at += 2;
            while (depth != 0 && at < content.size()) {
                if (content.substr(at).starts_with("/*")) {
                    ++depth;
                    at += 2;
                } else if (content.substr(at).starts_with("*/")) {
                    --depth;
                    at += 2;
                } else {
                    ++at;
                }
            }
        } else if (rest.starts_with("\"\"\"")) {
            const auto end = content.find("\"\"\"", at + 3);
            at = end == std::string_view::npos ? content.size() : end + 3;
        } else if (content[at] == '"') {
            const auto start = ++at;
            while (at < content.size() && content[at] != '"') {
                at += (content[at] == '\\' && at + 1 < content.size()) ? 2 : 1;
            }
            if (at < content.size()) {
                result.emplace(content.substr(start, at++ - start));
            }
        } else {
            ++at;
        }
    }
    return result;
}

} // namespace vedit::scala

#pragma once

#include <filesystem>
#include <optional>
#include <set>
#include <string>
#include <string_view>
#include <vector>

namespace vedit::scala {

struct Profile {
    std::string id;
    std::filesystem::path root;
    std::filesystem::path descriptor;
    std::filesystem::path seed;
    std::string cacheKey;
    std::filesystem::path commonFiles;
    std::filesystem::path example;
    std::string toolVariable;
    std::filesystem::path toolValue;
    std::vector<std::string> markers;
};

bool validProfileId(std::string_view id);
std::optional<Profile> loadProfile(std::string_view id, const std::filesystem::path &root,
                                   const std::filesystem::path &descriptor = {});
std::set<std::string> sbtStrings(const std::filesystem::path &build);

} // namespace vedit::scala

#pragma once

#include "profile.h"

#include <map>

namespace vedit::scala {

enum class ProjectKind { Unknown, Sbt, ScalaCli };

struct RunPlan {
    std::string tool;
    std::vector<std::string> args;
    std::map<std::string, std::string> environment;
    std::string diagnostic;
};

ProjectKind projectKind(const std::filesystem::path &root);
RunPlan scalaCliRun(const std::filesystem::path &root);
RunPlan sbtRun(const std::filesystem::path &root, std::vector<Profile> profiles);

} // namespace vedit::scala

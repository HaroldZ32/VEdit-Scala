cmake_minimum_required(VERSION 3.25)
project(VEditScalaPlugin LANGUAGES CXX)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  enable_testing()
endif()

add_library(vedit_scala_profile OBJECT src/profile.cpp)
target_compile_features(vedit_scala_profile PRIVATE cxx_std_20)
target_include_directories(vedit_scala_profile SYSTEM PRIVATE third_party/picojson)
set_target_properties(vedit_scala_profile PROPERTIES CXX_EXTENSIONS OFF)

add_executable(vedit-scala src/scala_plugin.cpp src/project_run.cpp)
target_link_libraries(vedit-scala PRIVATE vedit_scala_profile)
target_include_directories(vedit-scala SYSTEM PRIVATE third_party/picojson)

add_executable(vedit-scala-profile-config src/profile_config.cpp)
target_link_libraries(vedit-scala-profile-config PRIVATE vedit_scala_profile)

foreach(target IN ITEMS vedit-scala vedit-scala-profile-config)
  target_compile_features(${target} PRIVATE cxx_std_20)
  set_target_properties(${target} PROPERTIES CXX_EXTENSIONS OFF)
  if(CMAKE_CXX_COMPILER_ID MATCHES "GNU|Clang")
    target_compile_options(${target} PRIVATE -Wall -Wextra -Wpedantic -Werror)
  endif()
endforeach()

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
  add_test(NAME vedit-scala-protocol
    COMMAND bash "${CMAKE_CURRENT_SOURCE_DIR}/tests/protocol.sh"
                 "$<TARGET_FILE:vedit-scala>" "${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures")
  add_test(NAME vedit-scala-profile-launcher
    COMMAND bash "${CMAKE_CURRENT_SOURCE_DIR}/tests/profile-launcher.sh"
                 "$<TARGET_FILE:vedit-scala-profile-config>")
  set_tests_properties(vedit-scala-protocol vedit-scala-profile-launcher PROPERTIES TIMEOUT 30)
endif()

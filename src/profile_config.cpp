#include "profile.h"

#include <iostream>

int main(int argc, char **argv)
{
    if (argc != 3 && argc != 4) {
        std::cerr << "usage: profile-config <provider-id> <provider-root> [descriptor]\n";
        return 2;
    }
    try {
        const auto profile = vedit::scala::loadProfile(argv[1], argv[2], argc == 4 ? argv[3] : "");
        if (profile) {
            std::cout << profile->seed.native() << '\n'
                      << profile->cacheKey << '\n'
                      << profile->commonFiles.native() << '\n'
                      << profile->example.native() << '\n'
                      << profile->toolVariable << '\n'
                      << profile->toolValue.native() << "\nok\n";
            return 0;
        }
    } catch (const std::exception &) {
        // The descriptor or its resources could not be read.
    }
    std::cerr << "Scala plugin: invalid profile descriptor or resource for " << argv[1] << '\n';
    return 1;
}

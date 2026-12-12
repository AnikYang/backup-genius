#pragma once

#include "BackupSet.h"

namespace bg {
struct BackupLocation {
    fs::path path;
    std::string name;
};

struct MemberInspection {
    std::string job, folder;
    bool enabled{true};
    int64_t protocol{}, generation{}, files{}, macOnly{}, versions{}, points{};
    bool pending{};
    std::optional<Time> lastPoint, lastCommit;
    std::string issue;
};

struct BackupInspection {
    Volume volume;
    fs::path location;
    std::string id;
    int layout{};
    int64_t revision{};
    bool pendingLayout{};
    std::vector<MemberInspection> members;
};

// Probes only standard locations. A custom standalone folder can be selected explicitly.
std::vector<BackupLocation> findBackupLocations();
BackupInspection inspectBackup(const fs::path& selection);
BackupInspection inspectBackup(const Tree& volumeRoot, Volume volume, const fs::path& selection);
}

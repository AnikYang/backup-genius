#include "BackupInspection.h"
#include "RestorePoints.h"

#include <stdexcept>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#endif

namespace bg {
namespace {
const auto setMarker = join(backupRoot, identityFile);
const auto setPending = join(storageFolder, "set/pending.json");

fs::path locationOnDisk(const Tree& disk, const fs::path& selection) {
    // Validate the selected directory without following a junction or a symlink.
    const Tree folder(selection);
    if (folder.root() != disk.root()) return folder.root();
    if (disk.entry(setMarker) || disk.entry(setPending)) return disk.root() / path(backupRoot);
    if (disk.entry(markerPath) || disk.entry(identityFile)) return disk.root();
    throw std::runtime_error("找不到备份配置。旧版备份请选择原备份文件夹。");
}

void readMember(Repository& repo, MemberInspection& member) {
    repo.open();
    member.generation = repo.generation;
    member.protocol = integer(repo.marker.at("version"));
    member.pending = repo.tree.entry(pendingPath).has_value();
    for (const auto& [relative, record] : repo.index.all("file")) {
        const auto& kind = record.at("source").at("kind");
        if (kind != "directory") ++member.files;
        if (!representable(relative) ||
            (kind == "symlink" && !record.at("attributes").value("windowsLink", false))) ++member.macOnly;
    }
    member.versions = repo.index.count("archive");
    const auto last = repo.index.get("meta", "lastCommitTime");
    if (!last.is_null()) member.lastCommit = decodeTime(last);
    const auto points = RestorePointStore(repo).list();
    member.points = static_cast<int64_t>(points.size());
    if (!points.empty()) member.lastPoint = decodeTime(points.front().at("date"));
}
}

std::vector<BackupLocation> findBackupLocations() {
    std::vector<BackupLocation> result;
#ifdef _WIN32
    const DWORD drives = GetLogicalDrives();
    for (int i = 0; i < 26; ++i) {
        if (!(drives & (1u << i))) continue;
        std::wstring root = L"A:\\";
        root[0] += static_cast<wchar_t>(i);
        const UINT type = GetDriveTypeW(root.c_str());
        if (type != DRIVE_FIXED && type != DRIVE_REMOVABLE) continue;
        try {
            const auto volume = inspect(root);
            if (!volume.external) continue;
            const Tree disk(volume.mount);
            if (disk.entry(setMarker) || disk.entry(setPending) || disk.entry(markerPath) || disk.entry(identityFile))
                result.push_back({disk.root(), volume.label.empty() ? utf8(disk.root()) : volume.label});
        } catch (const std::exception&) {
            // Unmounted, locked, inaccessible and unsupported volumes do not block other drives.
        }
    }
#endif
    return result;
}

BackupInspection inspectBackup(const fs::path& selection) {
    const Tree folder(selection);
    const auto volume = inspect(folder.root());
    return inspectBackup(Tree(volume.mount), volume, folder.root());
}

BackupInspection inspectBackup(const Tree& disk, Volume volume, const fs::path& selection) {
    BackupInspection report{};
    report.location = locationOnDisk(disk, selection);
    report.volume = std::move(volume);
    if (report.location == disk.root() / path(backupRoot)) {
        report.pendingLayout = disk.entry(setPending).has_value();
        const auto set = BackupSetStore::read(disk, report.volume.format);
        if (set || report.pendingLayout) {
            report.layout = 2;
            if (!set) return report; // Initial setup has not published the descriptor yet.
            report.id = set->id;
            report.revision = set->revision;
            for (const auto& mapping : set->mappings) {
                MemberInspection member{};
                member.job = mapping.job;
                member.folder = join(backupRoot, mapping.folder);
                member.enabled = mapping.enabled;
                try {
                    if (!representable(member.folder)) throw std::runtime_error("此目录名称需在 Mac 上打开");
                    Index cache(path(":memory:"));
                    Repository repo(Repository::member(disk, member.folder, member.job), cache, {}, {}, RepositoryAccess::inspect);
                    if (identifier(Repository::readMarker(repo.tree).at("job")) != member.job)
                        throw std::runtime_error("目录与任务标记不符");
                    readMember(repo, member);
                } catch (const std::exception& e) { member.issue = e.what(); }
                report.members.push_back(std::move(member));
            }
            disk.check();
            if (BackupSetStore::read(disk, report.volume.format) != set ||
                disk.entry(setPending).has_value() != report.pendingLayout)
                throw std::runtime_error("备份映射正在变化，请刷新后查看");
            return report;
        }
    }
    Tree target(report.location);
    const auto marker = Repository::readMarker(target);
    if (marker.at("format") != report.volume.format) throw std::runtime_error("备份配置与该卷的文件系统不符");
    Index cache(path(":memory:"));
    Repository repo(target, cache, {}, {}, RepositoryAccess::inspect);
    report.layout = target.entry(identityFile) ? 1 : 0;
    MemberInspection member{};
    member.job = report.id = identifier(marker.at("job"));
    member.folder = utf8(target.root().lexically_relative(disk.root()));
    readMember(repo, member);
    report.members.push_back(std::move(member));
    return report;
}
}

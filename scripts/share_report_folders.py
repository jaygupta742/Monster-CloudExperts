"""Share every report and dashboard folder with a group as Viewer (read-only).

Works on a Metadata API (mdapi) retrieve of the folders from the TARGET org, so existing shares keep that org's
groups, roles and usernames. Do not run it on the repo's source-format files: they hold another org's data.

  1. sf org list metadata --metadata-type ReportFolder --target-org <org> --json     (then DashboardFolder)
     Put every fullName in a package.xml under ReportFolder / DashboardFolder (retrieve accepts those names).
  2. sf project retrieve start --target-org <org> --manifest <package.xml> --target-metadata-dir <dir> --unzip
     Folder files land in <dir>/unpackaged/unpackaged/reports and /dashboards (nested folders in sub-folders).
     If report or dashboard files come along too, delete everything that is not a *-meta.xml folder file.
  3. python3 -I scripts/share_report_folders.py <dir>/unpackaged/unpackaged Reports_Viewers
     Patches the folder files and rewrites <root>/package.xml for deploying (folders deploy as Report / Dashboard).
  4. sf project deploy start --target-org <org> --metadata-dir <dir>/unpackaged/unpackaged
     Production's check-only validate runs every local Apex test (Monster Prod has 3 failing ones of its own), so skip
     validate for this package: a folder-only deploy runs no tests. Components can still be checked in QA first.

Folders already shared with the group, or with the whole organisation, are left alone.
"""
import sys
from pathlib import Path

root = Path(sys.argv[1])
group = sys.argv[2]

SHARE = (
    "    <folderShares>\n"
    "        <accessLevel>View</accessLevel>\n"
    f"        <sharedTo>{group}</sharedTo>\n"
    "        <sharedToType>Group</sharedToType>\n"
    "    </folderShares>\n"
)

changed = skipped = 0
for sub in ("reports", "dashboards"):
    for f in sorted((root / sub).rglob("*-meta.xml")):  # rglob: nested folders live in sub-directories
        text = f.read_text(encoding="utf-8")
        already_group = f"<sharedTo>{group}</sharedTo>" in text
        org_wide = "<sharedToType>Organization</sharedToType>" in text
        if already_group or org_wide or "    <name>" not in text:
            skipped += 1
            continue
        f.write_text(text.replace("    <name>", SHARE + "    <name>", 1), encoding="utf-8")
        changed += 1
print(f"patched={changed} skipped={skipped}")


def members(sub):
    return sorted(str(f.relative_to(root / sub))[: -len("-meta.xml")] for f in (root / sub).rglob("*-meta.xml"))


# The deploy API rejects ReportFolder / DashboardFolder in package.xml; folders go in as Report / Dashboard.
types = ""
for type_name, sub in (("Report", "reports"), ("Dashboard", "dashboards")):
    names = members(sub)
    if names:
        types += "    <types>\n" + "".join(f"        <members>{n}</members>\n" for n in names) + f"        <name>{type_name}</name>\n    </types>\n"
(root / "package.xml").write_text(
    '<?xml version="1.0" encoding="UTF-8"?>\n<Package xmlns="http://soap.sforce.com/2006/04/metadata">\n'
    + types + "    <version>61.0</version>\n</Package>\n", encoding="utf-8")


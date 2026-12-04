"""Lock the 'Reports Viewer' profile down in one org, after the profile has been deployed there.

A profile created through the Metadata API starts from a template that switches on tabs, object
create/edit/delete, system permissions, Apex classes and Visualforce pages. The profile file in the repo
lists what is known, but every org has different leftovers (QA and Prod differ), so this script asks the
target org what the profile really grants and switches the rest off.

  python3 -I scripts/lock_down_reports_profile.py "Monster Prod"            # show what would change
  python3 -I scripts/lock_down_reports_profile.py "Monster Prod" --apply    # change it, then re-check

Run it from the repository root. It only ever turns things OFF, by deploying a partial profile. Read access is
left alone (the Reports_Viewer_Data_Access permission set and the template provide it). Re-running is safe.
"""
import json
import shutil
import subprocess
import sys
from pathlib import Path
from xml.sax.saxutils import escape

PROFILE = "Reports Viewer"
ALLOWED_TABS = {"standard-report", "standard-Dashboard"}
# Platform-licence rules force the first two on; FlowUFLRequired is a restriction, not a grant.
ALLOWED_PERMISSIONS = {"ActivitiesAccess", "ChatterInternalUser", "ExportReport", "FlowUFLRequired",
                       "LightningExperienceUser", "RunReports", "ViewHelpLink"}


def sf(*args):
    out = subprocess.run(["sf", *args, "--json"], capture_output=True, text=True)
    try:
        body = json.loads(out.stdout)
    except ValueError:
        raise SystemExit(f"sf {' '.join(args[:3])} failed: {out.stderr.strip() or out.stdout.strip()}")
    if body.get("status", 0) != 0:
        raise SystemExit(f"sf {' '.join(args[:3])} failed: {body.get('message') or body}")
    return body["result"]


class Org:
    def __init__(self, alias):
        self.alias = alias

    def query(self, soql):
        return sf("data", "query", "--target-org", self.alias, "--query", soql)["records"]


def find_leftovers(org):
    ps_rows = org.query(f"SELECT Id FROM PermissionSet WHERE Profile.Name = '{PROFILE}'")
    if not ps_rows:
        raise SystemExit(f"Profile '{PROFILE}' does not exist in {org.alias}; deploy it first.")
    ps = ps_rows[0]["Id"]

    tabs = [r["Name"] for r in org.query(
        f"SELECT Name FROM PermissionSetTabSetting WHERE ParentId = '{ps}' AND Visibility != 'None'")
        if r["Name"] not in ALLOWED_TABS]

    objects = [(r["SobjectType"], r["PermissionsRead"], r["PermissionsViewAllRecords"]) for r in org.query(
        "SELECT SobjectType, PermissionsRead, PermissionsViewAllRecords FROM ObjectPermissions "
        f"WHERE ParentId = '{ps}' AND (PermissionsCreate = true OR PermissionsEdit = true "
        "OR PermissionsDelete = true OR PermissionsModifyAllRecords = true)")]

    record = org.query(f"SELECT FIELDS(ALL) FROM PermissionSet WHERE Id = '{ps}' LIMIT 1")[0]
    permissions = sorted(k[len("Permissions"):] for k, v in record.items()
                         if k.startswith("Permissions") and v is True
                         and k[len("Permissions"):] not in ALLOWED_PERMISSIONS)

    def named(entity_type, sobject):
        ids = [r["SetupEntityId"] for r in org.query(
            f"SELECT SetupEntityId FROM SetupEntityAccess WHERE ParentId = '{ps}' AND SetupEntityType = '{entity_type}'")]
        names = []
        for i in range(0, len(ids), 150):
            chunk = ",".join(f"'{x}'" for x in ids[i:i + 150])
            for r in org.query(f"SELECT Name, NamespacePrefix FROM {sobject} WHERE Id IN ({chunk})"):
                names.append(f"{r['NamespacePrefix']}__{r['Name']}" if r["NamespacePrefix"] else r["Name"])
        return sorted(names)

    apps = org.query(f"SELECT COUNT(Id) n FROM SetupEntityAccess WHERE ParentId = '{ps}' AND SetupEntityType = 'TabSet'")[0]["n"]
    return {"tabs": sorted(tabs), "objects": sorted(objects), "permissions": permissions,
            "classes": named("ApexClass", "ApexClass"), "pages": named("ApexPage", "ApexPage"), "app_count": apps}


def is_clean(found):
    return not (found["tabs"] or found["objects"] or found["permissions"] or found["classes"] or found["pages"]) \
        and found["app_count"] <= 1


def partial_profile(found):
    xml = ['<?xml version="1.0" encoding="UTF-8"?>', '<Profile xmlns="http://soap.sforce.com/2006/04/metadata">']
    for name in found["classes"]:
        xml += ["    <classAccesses>", f"        <apexClass>{escape(name)}</apexClass>",
                "        <enabled>false</enabled>", "    </classAccesses>"]
    for name, read, view_all in found["objects"]:
        xml += ["    <objectPermissions>", "        <allowCreate>false</allowCreate>", "        <allowDelete>false</allowDelete>",
                "        <allowEdit>false</allowEdit>", f"        <allowRead>{str(bool(read)).lower()}</allowRead>",
                "        <modifyAllRecords>false</modifyAllRecords>", f"        <object>{escape(name)}</object>",
                f"        <viewAllRecords>{str(bool(view_all)).lower()}</viewAllRecords>", "    </objectPermissions>"]
    for name in found["pages"]:
        xml += ["    <pageAccesses>", f"        <apexPage>{escape(name)}</apexPage>", "        <enabled>false</enabled>",
                "    </pageAccesses>"]
    for name in found["tabs"]:
        xml += ["    <tabVisibilities>", f"        <tab>{escape(name)}</tab>", "        <visibility>Hidden</visibility>",
                "    </tabVisibilities>"]
    for name in found["permissions"]:
        xml += ["    <userPermissions>", "        <enabled>false</enabled>", f"        <name>{name}</name>",
                "    </userPermissions>"]
    xml.append("</Profile>")
    return "\n".join(xml) + "\n"


def report(found):
    print(f"  tabs still visible      : {found['tabs'] or 'none'}")
    print(f"  create/edit/delete on   : {[o[0] for o in found['objects']] or 'none'}")
    print(f"  extra system permissions: {found['permissions'] or 'none'}")
    print(f"  Apex classes granted    : {len(found['classes'])}")
    print(f"  Visualforce pages       : {len(found['pages'])}")
    print(f"  apps assigned           : {found['app_count']} (should be 1: Reports_Viewer)")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        raise SystemExit(__doc__)
    org = Org(args[0])
    print(f"Checking '{PROFILE}' in {org.alias} ...")
    found = find_leftovers(org)
    report(found)
    if is_clean(found):
        print("Already locked down.")
        return
    if "--apply" not in sys.argv:
        print("Run again with --apply to switch these off.")
        return

    work = Path(".tmp_lockdown")
    shutil.rmtree(work, ignore_errors=True)
    (work / "profiles").mkdir(parents=True)
    try:
        (work / "profiles" / f"{PROFILE}.profile").write_text(partial_profile(found), encoding="utf-8")
        (work / "package.xml").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n<Package xmlns="http://soap.sforce.com/2006/04/metadata">\n'
            f'    <types><members>{PROFILE}</members><name>Profile</name></types>\n    <version>61.0</version>\n</Package>\n')
        result = subprocess.run(["sf", "project", "deploy", "start", "--target-org", org.alias, "--metadata-dir", str(work),
                                 "--wait", "10", "--json"], capture_output=True, text=True)
        body = json.loads(result.stdout)
        if body.get("status", 0) != 0:
            raise SystemExit(f"Deploy failed: {json.dumps(body.get('result', body), indent=1)[:2000]}")
    finally:
        shutil.rmtree(work, ignore_errors=True)

    print("Deployed. Re-checking ...")
    found = find_leftovers(org)
    report(found)
    if not is_clean(found):
        raise SystemExit("Some grants remain (Salesforce may force them on for this licence).")
    print("Locked down.")


if __name__ == "__main__":
    main()

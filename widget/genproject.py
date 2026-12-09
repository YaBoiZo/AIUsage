#!/usr/bin/env python3
"""
Generates AIUsage.xcodeproj.

Hand-maintaining a .pbxproj is miserable, and xcodegen isn't installed, so the
project is emitted from this description instead. Re-run it after adding or
removing a source file.

Two targets:
  AIUsageHost   - the container app (macOS requires one for a widget to appear)
  AIUsageWidget - the WidgetKit extension, embedded into the host's PlugIns
"""

import hashlib
from pathlib import Path

HERE = Path(__file__).parent
HOST_ID = "local.aiusage"
WIDGET_ID = "local.aiusage.widget"
DEPLOY = "14.0"

HOST_SOURCES = ["Host/HostApp.swift", "Shared/Snapshot.swift", "Shared/WidgetViews.swift"]
WIDGET_SOURCES = ["Widget/AIUsageWidget.swift", "Shared/Snapshot.swift", "Shared/WidgetViews.swift"]

_seen: set[str] = set()


def oid(*parts: str) -> str:
    """Stable 24-hex object id derived from a name, so reruns are diff-clean."""
    key = "/".join(parts)
    value = hashlib.sha1(key.encode()).hexdigest()[:24].upper()
    assert value not in _seen or key, key
    _seen.add(value)
    return value


def file_type(path: str) -> str:
    if path.endswith(".swift"):
        return "sourcecode.swift"
    if path.endswith(".plist"):
        return "text.plist.xml"
    if path.endswith(".entitlements"):
        return "text.plist.entitlements"
    return "text"


lines: list[str] = []
add = lines.append

# ---------------------------------------------------------------- file refs
all_files = sorted(set(HOST_SOURCES + WIDGET_SOURCES + [
    "Host/Info.plist", "Host/Host.entitlements",
    "Widget/Info.plist", "Widget/Widget.entitlements",
]))

fileref = {p: oid("fileref", p) for p in all_files}
PRODUCT_HOST = oid("product", "host")
PRODUCT_WIDGET = oid("product", "widget")

# build files are per (target, path) because a shared source belongs to both
buildfile = {}
for target, sources in (("host", HOST_SOURCES), ("widget", WIDGET_SOURCES)):
    for p in sources:
        buildfile[(target, p)] = oid("buildfile", target, p)
EMBED_BUILDFILE = oid("buildfile", "embed", "widget")

# ---------------------------------------------------------------- groups
GROUP_ROOT = oid("group", "root")
GROUP_PRODUCTS = oid("group", "products")
GROUP_HOST = oid("group", "Host")
GROUP_SHARED = oid("group", "Shared")
GROUP_WIDGET = oid("group", "Widget")

# ---------------------------------------------------------------- phases
PHASE_SRC_HOST = oid("phase", "src", "host")
PHASE_SRC_WIDGET = oid("phase", "src", "widget")
PHASE_FRAMEWORKS_HOST = oid("phase", "fw", "host")
PHASE_FRAMEWORKS_WIDGET = oid("phase", "fw", "widget")
PHASE_RES_HOST = oid("phase", "res", "host")
PHASE_RES_WIDGET = oid("phase", "res", "widget")
PHASE_EMBED = oid("phase", "embed")

TARGET_HOST = oid("target", "host")
TARGET_WIDGET = oid("target", "widget")
PROJECT = oid("project")
PROXY = oid("proxy", "widget")
DEPENDENCY = oid("dependency", "widget")

CL_PROJECT = oid("cl", "project")
CL_HOST = oid("cl", "host")
CL_WIDGET = oid("cl", "widget")
BC = {
    ("project", "Debug"): oid("bc", "project", "Debug"),
    ("project", "Release"): oid("bc", "project", "Release"),
    ("host", "Debug"): oid("bc", "host", "Debug"),
    ("host", "Release"): oid("bc", "host", "Release"),
    ("widget", "Debug"): oid("bc", "widget", "Debug"),
    ("widget", "Release"): oid("bc", "widget", "Release"),
}

# ================================================================== emit
add("// !$*UTF8*$!")
add("{")
add("\tarchiveVersion = 1;")
add("\tclasses = {};")
add("\tobjectVersion = 60;")
add("\tobjects = {")

add("\n/* Begin PBXBuildFile section */")
for (target, path), ident in sorted(buildfile.items(), key=lambda kv: kv[1]):
    add(f"\t\t{ident} /* {path} in Sources */ = {{isa = PBXBuildFile; "
        f"fileRef = {fileref[path]}; }};")
add(f"\t\t{EMBED_BUILDFILE} /* AIUsageWidget.appex in Embed */ = {{isa = PBXBuildFile; "
    f"fileRef = {PRODUCT_WIDGET}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};")
add("/* End PBXBuildFile section */")

add("\n/* Begin PBXContainerItemProxy section */")
add(f"""\t\t{PROXY} = {{
\t\t\tisa = PBXContainerItemProxy;
\t\t\tcontainerPortal = {PROJECT};
\t\t\tproxyType = 1;
\t\t\tremoteGlobalIDString = {TARGET_WIDGET};
\t\t\tremoteInfo = AIUsageWidget;
\t\t}};""")
add("/* End PBXContainerItemProxy section */")

add("\n/* Begin PBXCopyFilesBuildPhase section */")
add(f"""\t\t{PHASE_EMBED} /* Embed Foundation Extensions */ = {{
\t\t\tisa = PBXCopyFilesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tdstPath = "";
\t\t\tdstSubfolderSpec = 13;
\t\t\tfiles = (
\t\t\t\t{EMBED_BUILDFILE} /* AIUsageWidget.appex in Embed */,
\t\t\t);
\t\t\tname = "Embed Foundation Extensions";
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};""")
add("/* End PBXCopyFilesBuildPhase section */")

add("\n/* Begin PBXFileReference section */")
for path in all_files:
    add(f"\t\t{fileref[path]} /* {path} */ = {{isa = PBXFileReference; "
        f"lastKnownFileType = {file_type(path)}; path = {Path(path).name}; "
        f"sourceTree = \"<group>\"; }};")
add(f"\t\t{PRODUCT_HOST} /* AI Usage.app */ = {{isa = PBXFileReference; "
    f"explicitFileType = wrapper.application; includeInIndex = 0; "
    f"path = \"AI Usage.app\"; sourceTree = BUILT_PRODUCTS_DIR; }};")
add(f"\t\t{PRODUCT_WIDGET} /* AIUsageWidget.appex */ = {{isa = PBXFileReference; "
    f"explicitFileType = \"wrapper.app-extension\"; includeInIndex = 0; "
    f"path = AIUsageWidget.appex; sourceTree = BUILT_PRODUCTS_DIR; }};")
add("/* End PBXFileReference section */")

add("\n/* Begin PBXFrameworksBuildPhase section */")
for ident in (PHASE_FRAMEWORKS_HOST, PHASE_FRAMEWORKS_WIDGET):
    add(f"""\t\t{ident} = {{
\t\t\tisa = PBXFrameworksBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = ();
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};""")
add("/* End PBXFrameworksBuildPhase section */")


def group(ident: str, name: str, children: list[str], path: str | None = None) -> None:
    add(f"\t\t{ident} /* {name} */ = {{")
    add("\t\t\tisa = PBXGroup;")
    add("\t\t\tchildren = (")
    for child in children:
        add(f"\t\t\t\t{child},")
    add("\t\t\t);")
    if path:
        add(f"\t\t\tpath = {path};")
    else:
        add(f"\t\t\tname = \"{name}\";")
    add("\t\t\tsourceTree = \"<group>\";")
    add("\t\t};")


add("\n/* Begin PBXGroup section */")
group(GROUP_ROOT, "AIUsage", [GROUP_HOST, GROUP_SHARED, GROUP_WIDGET, GROUP_PRODUCTS])
group(GROUP_HOST, "Host",
      [fileref[p] for p in all_files if p.startswith("Host/")], path="Host")
group(GROUP_SHARED, "Shared",
      [fileref[p] for p in all_files if p.startswith("Shared/")], path="Shared")
group(GROUP_WIDGET, "Widget",
      [fileref[p] for p in all_files if p.startswith("Widget/")], path="Widget")
group(GROUP_PRODUCTS, "Products", [PRODUCT_HOST, PRODUCT_WIDGET])
add("/* End PBXGroup section */")

add("\n/* Begin PBXNativeTarget section */")
add(f"""\t\t{TARGET_HOST} /* AIUsageHost */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {CL_HOST};
\t\t\tbuildPhases = (
\t\t\t\t{PHASE_SRC_HOST},
\t\t\t\t{PHASE_FRAMEWORKS_HOST},
\t\t\t\t{PHASE_RES_HOST},
\t\t\t\t{PHASE_EMBED},
\t\t\t);
\t\t\tbuildRules = ();
\t\t\tdependencies = (
\t\t\t\t{DEPENDENCY},
\t\t\t);
\t\t\tname = AIUsageHost;
\t\t\tproductName = AIUsageHost;
\t\t\tproductReference = {PRODUCT_HOST};
\t\t\tproductType = "com.apple.product-type.application";
\t\t}};""")
add(f"""\t\t{TARGET_WIDGET} /* AIUsageWidget */ = {{
\t\t\tisa = PBXNativeTarget;
\t\t\tbuildConfigurationList = {CL_WIDGET};
\t\t\tbuildPhases = (
\t\t\t\t{PHASE_SRC_WIDGET},
\t\t\t\t{PHASE_FRAMEWORKS_WIDGET},
\t\t\t\t{PHASE_RES_WIDGET},
\t\t\t);
\t\t\tbuildRules = ();
\t\t\tdependencies = ();
\t\t\tname = AIUsageWidget;
\t\t\tproductName = AIUsageWidget;
\t\t\tproductReference = {PRODUCT_WIDGET};
\t\t\tproductType = "com.apple.product-type.app-extension";
\t\t}};""")
add("/* End PBXNativeTarget section */")

add("\n/* Begin PBXProject section */")
add(f"""\t\t{PROJECT} = {{
\t\t\tisa = PBXProject;
\t\t\tattributes = {{
\t\t\t\tBuildIndependentTargetsInParallel = 1;
\t\t\t\tLastSwiftUpdateCheck = 2660;
\t\t\t\tLastUpgradeCheck = 2660;
\t\t\t\tTargetAttributes = {{
\t\t\t\t\t{TARGET_HOST} = {{ CreatedOnToolsVersion = 26.6; }};
\t\t\t\t\t{TARGET_WIDGET} = {{ CreatedOnToolsVersion = 26.6; }};
\t\t\t\t}};
\t\t\t}};
\t\t\tbuildConfigurationList = {CL_PROJECT};
\t\t\tdevelopmentRegion = en;
\t\t\thasScannedForEncodings = 0;
\t\t\tknownRegions = ( en, Base, );
\t\t\tmainGroup = {GROUP_ROOT};
\t\t\tproductRefGroup = {GROUP_PRODUCTS};
\t\t\tprojectDirPath = "";
\t\t\tprojectRoot = "";
\t\t\ttargets = (
\t\t\t\t{TARGET_HOST},
\t\t\t\t{TARGET_WIDGET},
\t\t\t);
\t\t}};""")
add("/* End PBXProject section */")

add("\n/* Begin PBXResourcesBuildPhase section */")
for ident in (PHASE_RES_HOST, PHASE_RES_WIDGET):
    add(f"""\t\t{ident} = {{
\t\t\tisa = PBXResourcesBuildPhase;
\t\t\tbuildActionMask = 2147483647;
\t\t\tfiles = ();
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};""")
add("/* End PBXResourcesBuildPhase section */")

add("\n/* Begin PBXSourcesBuildPhase section */")
for ident, target, sources in (
    (PHASE_SRC_HOST, "host", HOST_SOURCES),
    (PHASE_SRC_WIDGET, "widget", WIDGET_SOURCES),
):
    add(f"\t\t{ident} = {{")
    add("\t\t\tisa = PBXSourcesBuildPhase;")
    add("\t\t\tbuildActionMask = 2147483647;")
    add("\t\t\tfiles = (")
    for path in sources:
        add(f"\t\t\t\t{buildfile[(target, path)]} /* {path} in Sources */,")
    add("\t\t\t);")
    add("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
    add("\t\t};")
add("/* End PBXSourcesBuildPhase section */")

add("\n/* Begin PBXTargetDependency section */")
add(f"""\t\t{DEPENDENCY} = {{
\t\t\tisa = PBXTargetDependency;
\t\t\ttarget = {TARGET_WIDGET};
\t\t\ttargetProxy = {PROXY};
\t\t}};""")
add("/* End PBXTargetDependency section */")

# ---------------------------------------------------------------- settings
COMMON = f"""\t\t\t\tALWAYS_SEARCH_USER_PATHS = NO;
\t\t\t\tCLANG_ENABLE_OBJC_ARC = YES;
\t\t\t\tCODE_SIGN_IDENTITY = "-";
\t\t\t\tCODE_SIGN_STYLE = Manual;
\t\t\t\tDEVELOPMENT_TEAM = "";
\t\t\t\tPROVISIONING_PROFILE_SPECIFIER = "";
\t\t\t\tENABLE_HARDENED_RUNTIME = NO;
\t\t\t\tMACOSX_DEPLOYMENT_TARGET = {DEPLOY};
\t\t\t\tSDKROOT = macosx;
\t\t\t\tSWIFT_VERSION = 5.0;"""

TARGET_COMMON = """\t\t\t\tCOMBINE_HIDPI_IMAGES = YES;
\t\t\t\tCURRENT_PROJECT_VERSION = 1;
\t\t\t\tENABLE_PREVIEWS = YES;
\t\t\t\tGENERATE_INFOPLIST_FILE = NO;
\t\t\t\tMARKETING_VERSION = 1.0;
\t\t\t\tSWIFT_EMIT_LOC_STRINGS = YES;"""

add("\n/* Begin XCBuildConfiguration section */")
for name in ("Debug", "Release"):
    opt = ("SWIFT_OPTIMIZATION_LEVEL = \"-Onone\"; ONLY_ACTIVE_ARCH = YES;"
           if name == "Debug" else "SWIFT_OPTIMIZATION_LEVEL = \"-O\";")
    add(f"""\t\t{BC[("project", name)]} = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{COMMON}
\t\t\t\t{opt}
\t\t\t}};
\t\t\tname = {name};
\t\t}};""")
    add(f"""\t\t{BC[("host", name)]} = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{TARGET_COMMON}
\t\t\t\tCODE_SIGN_ENTITLEMENTS = Host/Host.entitlements;
\t\t\t\tINFOPLIST_FILE = Host/Info.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {HOST_ID};
\t\t\t\tPRODUCT_NAME = "AI Usage";
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = ( "$(inherited)", "@executable_path/../Frameworks", );
\t\t\t}};
\t\t\tname = {name};
\t\t}};""")
    add(f"""\t\t{BC[("widget", name)]} = {{
\t\t\tisa = XCBuildConfiguration;
\t\t\tbuildSettings = {{
{TARGET_COMMON}
\t\t\t\tCODE_SIGN_ENTITLEMENTS = Widget/Widget.entitlements;
\t\t\t\tINFOPLIST_FILE = Widget/Info.plist;
\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = {WIDGET_ID};
\t\t\t\tPRODUCT_NAME = AIUsageWidget;
\t\t\t\tSKIP_INSTALL = YES;
\t\t\t\tLD_RUNPATH_SEARCH_PATHS = ( "$(inherited)", "@executable_path/../Frameworks", "@executable_path/../../../../Frameworks", );
\t\t\t}};
\t\t\tname = {name};
\t\t}};""")
add("/* End XCBuildConfiguration section */")

add("\n/* Begin XCConfigurationList section */")
for ident, key in ((CL_PROJECT, "project"), (CL_HOST, "host"), (CL_WIDGET, "widget")):
    add(f"""\t\t{ident} = {{
\t\t\tisa = XCConfigurationList;
\t\t\tbuildConfigurations = (
\t\t\t\t{BC[(key, "Debug")]},
\t\t\t\t{BC[(key, "Release")]},
\t\t\t);
\t\t\tdefaultConfigurationIsVisible = 0;
\t\t\tdefaultConfigurationName = Release;
\t\t}};""")
add("/* End XCConfigurationList section */")

add("\t};")
add(f"\trootObject = {PROJECT};")
add("}")

proj = HERE / "AIUsage.xcodeproj"
proj.mkdir(exist_ok=True)
(proj / "project.pbxproj").write_text("\n".join(lines) + "\n")
print(f"wrote {proj}/project.pbxproj")

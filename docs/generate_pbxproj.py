#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""根据源码目录生成 Xcode project.pbxproj（新增 .swift 文件后可重新运行）。"""
from pathlib import Path
import hashlib

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "LXTsoft全能扫描"
PROJ = ROOT / "LXTsoft全能扫描.xcodeproj"
PRODUCT_NAME = "LXTsoft全能扫描"
BUNDLE_ID = "com.lxtsoft.scanner"

_seq = 0


def uid(seed: str) -> str:
    global _seq
    _seq += 1
    raw = f"{seed}:{_seq}".encode("utf-8")
    return hashlib.sha1(raw).hexdigest()[:24].upper()


def q(s: str) -> str:
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'


swift_files = sorted(p.relative_to(SRC).as_posix() for p in SRC.rglob("*.swift"))
info_plist = "Resources/Info.plist"
icon_path = "Resources/AppIcon.appiconset"

# 固定主对象 ID
project_id = uid("project")
main_group_id = uid("main_group")
products_group_id = uid("products_group")
app_ref_id = uid("app_product")
app_target_id = uid("app_target")
sources_phase_id = uid("sources_phase")
resources_phase_id = uid("resources_phase")
frameworks_phase_id = uid("frameworks_phase")
project_config_list_id = uid("proj_config_list")
target_config_list_id = uid("target_config_list")
debug_proj_id = uid("debug_proj")
release_proj_id = uid("release_proj")
debug_target_id = uid("debug_target")
release_target_id = uid("release_target")
src_group_id = uid("src_group")
info_ref_id = uid("info_plist")
icon_ref_id = uid("appicon")

# 为每个目录创建 group
dirs = sorted({str(Path(f).parent) for f in swift_files})
dir_group_ids = {d: uid(f"dir:{d}") for d in dirs if d != "."}
dir_group_ids["Resources"] = dir_group_ids.get("Resources") or uid("dir:Resources")

# 文件引用与构建文件
swift_ref_ids = {}
swift_build_ids = {}
for f in swift_files:
    swift_ref_ids[f] = uid(f"ref:{f}")
    swift_build_ids[f] = uid(f"build:{f}")

lines = []
out = lines.append
out("// !$*UTF8*$!")
out("{")
out("\tarchiveVersion = 1;")
out("\tclasses = {")
out("\t};")
out("\tobjectVersion = 56;")
out("\tobjects = {")

# PBXBuildFile
out("/* Begin PBXBuildFile section */")
for f in swift_files:
    out(f"\t\t{swift_build_ids[f]} /* {Path(f).name} in Sources */ = {{isa = PBXBuildFile; fileRef = {swift_ref_ids[f]} /* {Path(f).name} */; }};")
icon_build_id = uid("build:appicon")
out(f"\t\t{icon_build_id} /* AppIcon.appiconset in Resources */ = {{isa = PBXBuildFile; fileRef = {icon_ref_id} /* AppIcon.appiconset */; }};")
out("/* End PBXBuildFile section */")

# PBXFileReference
out("/* Begin PBXFileReference section */")
out(f"\t\t{app_ref_id} /* {PRODUCT_NAME}.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = {q(PRODUCT_NAME + '.app')}; sourceTree = BUILT_PRODUCTS_DIR; }};")
for f in swift_files:
    out(f"\t\t{swift_ref_ids[f]} /* {Path(f).name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(Path(f).name)}; sourceTree = \"<group>\"; }};")
out(f"\t\t{info_ref_id} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = Info.plist; sourceTree = \"<group>\"; }};")
out(f"\t\t{icon_ref_id} /* AppIcon.appiconset */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; path = AppIcon.appiconset; sourceTree = \"<group>\"; }};")
out("/* End PBXFileReference section */")

# PBXFrameworksBuildPhase
out("/* Begin PBXFrameworksBuildPhase section */")
out(f"\t\t{frameworks_phase_id} /* Frameworks */ = {{")
out("\t\t\tisa = PBXFrameworksBuildPhase;")
out("\t\t\tbuildActionMask = 2147483647;")
out("\t\t\tfiles = (")
out("\t\t\t);")
out("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
out("\t\t};")
out("/* End PBXFrameworksBuildPhase section */")

# PBXGroup
out("/* Begin PBXGroup section */")
out(f"\t\t{main_group_id} = {{")
out("\t\t\tisa = PBXGroup;")
out("\t\t\tchildren = (")
out(f"\t\t\t\t{src_group_id} /* {PRODUCT_NAME} */,")
out(f"\t\t\t\t{products_group_id} /* Products */,")
out("\t\t\t);")
out("\t\t\tsourceTree = \"<group>\";")
out("\t\t};")
out(f"\t\t{products_group_id} /* Products */ = {{")
out("\t\t\tisa = PBXGroup;")
out("\t\t\tchildren = (")
out(f"\t\t\t\t{app_ref_id} /* {PRODUCT_NAME}.app */,")
out("\t\t\t);")
out("\t\t\tname = Products;")
out("\t\t\tsourceTree = \"<group>\";")
out("\t\t};")
out(f"\t\t{src_group_id} /* {PRODUCT_NAME} */ = {{")
out("\t\t\tisa = PBXGroup;")
out("\t\t\tchildren = (")
for d in dirs:
    if d in dir_group_ids:
        out(f"\t\t\t\t{dir_group_ids[d]} /* {d} */,")
out("\t\t\t);")
out(f"\t\t\tpath = {q(PRODUCT_NAME)};")
out("\t\t\tsourceTree = \"<group>\";")
out("\t\t};")
for d in sorted(dir_group_ids):
    gid = dir_group_ids[d]
    out(f"\t\t{gid} /* {d} */ = {{")
    out("\t\t\tisa = PBXGroup;")
    out("\t\t\tchildren = (")
    for f in swift_files:
        if str(Path(f).parent) == d:
            out(f"\t\t\t\t{swift_ref_ids[f]} /* {Path(f).name} */,")
    if d == "Resources":
        out(f"\t\t\t\t{info_ref_id} /* Info.plist */,")
        out(f"\t\t\t\t{icon_ref_id} /* AppIcon.appiconset */,")
    out("\t\t\t);")
    out(f"\t\t\tname = {q(d)};")
    out(f"\t\t\tpath = {q(d)};")
    out("\t\t\tsourceTree = \"<group>\";")
    out("\t\t};")
out("/* End PBXGroup section */")

# PBXNativeTarget
out("/* Begin PBXNativeTarget section */")
out(f"\t\t{app_target_id} /* {PRODUCT_NAME} */ = {{")
out("\t\t\tisa = PBXNativeTarget;")
out(f"\t\t\tbuildConfigurationList = {target_config_list_id} /* Build configuration list for PBXNativeTarget \"{PRODUCT_NAME}\" */;")
out("\t\t\tbuildPhases = (")
out(f"\t\t\t\t{sources_phase_id} /* Sources */,")
out(f"\t\t\t\t{frameworks_phase_id} /* Frameworks */,")
out(f"\t\t\t\t{resources_phase_id} /* Resources */,")
out("\t\t\t);")
out("\t\t\tbuildRules = (")
out("\t\t\t);")
out("\t\t\tdependencies = (")
out("\t\t\t);")
out(f"\t\t\tname = {q(PRODUCT_NAME)};")
out(f"\t\t\tproductName = {q(PRODUCT_NAME)};")
out(f"\t\t\tproductReference = {app_ref_id} /* {PRODUCT_NAME}.app */;")
out("\t\t\tproductType = \"com.apple.product-type.application\";")
out("\t\t};")
out("/* End PBXNativeTarget section */")

# PBXProject
out("/* Begin PBXProject section */")
out(f"\t\t{project_id} /* Project object */ = {{")
out("\t\t\tisa = PBXProject;")
out("\t\t\tattributes = {")
out("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
out("\t\t\t\tLastSwiftUpdateCheck = 1500;")
out("\t\t\t\tLastUpgradeCheck = 1500;")
out("\t\t\t};")
out(f"\t\t\tbuildConfigurationList = {project_config_list_id} /* Build configuration list for PBXProject \"{PRODUCT_NAME}\" */;")
out("\t\t\tcompatibilityVersion = \"Xcode 13.0\";")
out("\t\t\tdevelopmentRegion = zh_CN;")
out("\t\t\thasScannedForEncodings = 0;")
out("\t\t\tknownRegions = (")
out("\t\t\t\tzh_CN,")
out("\t\t\t\ten,")
out("\t\t\t\tBase,")
out("\t\t\t);")
out(f"\t\t\tmainGroup = {main_group_id};")
out(f"\t\t\tproductRefGroup = {products_group_id} /* Products */;")
out("\t\t\tprojectDirPath = \"\";")
out("\t\t\tprojectRoot = \"\";")
out("\t\t\ttargets = (")
out(f"\t\t\t\t{app_target_id} /* {PRODUCT_NAME} */,")
out("\t\t\t);")
out("\t\t};")
out("/* End PBXProject section */")

# PBXResourcesBuildPhase
out("/* Begin PBXResourcesBuildPhase section */")
out(f"\t\t{resources_phase_id} /* Resources */ = {{")
out("\t\t\tisa = PBXResourcesBuildPhase;")
out("\t\t\tbuildActionMask = 2147483647;")
out("\t\t\tfiles = (")
out(f"\t\t\t\t{icon_build_id} /* AppIcon.appiconset in Resources */,")
out("\t\t\t);")
out("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
out("\t\t};")
out("/* End PBXResourcesBuildPhase section */")

# PBXSourcesBuildPhase
out("/* Begin PBXSourcesBuildPhase section */")
out(f"\t\t{sources_phase_id} /* Sources */ = {{")
out("\t\t\tisa = PBXSourcesBuildPhase;")
out("\t\t\tbuildActionMask = 2147483647;")
out("\t\t\tfiles = (")
for f in swift_files:
    out(f"\t\t\t\t{swift_build_ids[f]} /* {Path(f).name} in Sources */,")
out("\t\t\t);")
out("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
out("\t\t};")
out("/* End PBXSourcesBuildPhase section */")

# XCBuildConfiguration - Project
common_proj = [
    ("ALWAYS_SEARCH_USER_PATHS", "NO"),
    ("CLANG_ENABLE_MODULES", "YES"),
    ("CLANG_ENABLE_OBJC_ARC", "YES"),
    ("COPY_PHASE_STRIP", "NO"),
    ("ENABLE_STRICT_OBJC_MSGSEND", "YES"),
    ("GCC_C_LANGUAGE_STANDARD", "gnu11"),
    ("GCC_NO_COMMON_BLOCKS", "YES"),
    ("IPHONEOS_DEPLOYMENT_TARGET", "15.0"),
    ("SDKROOT", "iphoneos"),
    ("SWIFT_OPTIMIZATION_LEVEL", '"-Onone"'),
]
out("/* Begin XCBuildConfiguration section */")
for cfg_id, cfg_name, extra in [
    (debug_proj_id, "Debug", [("DEBUG_INFORMATION_FORMAT", "dwarf"), ("ENABLE_TESTABILITY", "YES"), ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "DEBUG")]),
    (release_proj_id, "Release", [("DEBUG_INFORMATION_FORMAT", "dwarf-with-dsym"), ("SWIFT_COMPILATION_MODE", "wholemodule"), ("SWIFT_OPTIMIZATION_LEVEL", '"-O"')]),
]:
    out(f"\t\t{cfg_id} /* {cfg_name} */ = {{")
    out("\t\t\tisa = XCBuildConfiguration;")
    out("\t\t\tbuildSettings = {")
    for k, v in common_proj + extra:
        out(f"\t\t\t\t{k} = {v};")
    out("\t\t\t};")
    out(f"\t\t\tname = {cfg_name};")
    out("\t\t};")

# XCBuildConfiguration - Target
common_target = [
    ("ASSETCATALOG_COMPILER_APPICON_NAME", "AppIcon"),
    ("CODE_SIGN_STYLE", "Automatic"),
    ("CURRENT_PROJECT_VERSION", "1"),
    ("ENABLE_PREVIEWS", "YES"),
    ("GENERATE_INFOPLIST_FILE", "NO"),
    ("INFOPLIST_FILE", q("LXTsoft全能扫描/Resources/Info.plist")),
    ("IPHONEOS_DEPLOYMENT_TARGET", "15.0"),
    ("LD_RUNPATH_SEARCH_PATHS", '"$(inherited) @executable_path/Frameworks"'),
    ("MARKETING_VERSION", "1.0"),
    ("PRODUCT_BUNDLE_IDENTIFIER", BUNDLE_ID),
    ("PRODUCT_NAME", '"$(TARGET_NAME)"'),
    ("SWIFT_EMIT_LOC_STRINGS", "YES"),
    ("SWIFT_VERSION", "5.0"),
    ("TARGETED_DEVICE_FAMILY", "1"),
]
for cfg_id, cfg_name, extra in [
    (debug_target_id, "Debug", [("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "DEBUG"), ("SWIFT_OPTIMIZATION_LEVEL", '"-Onone"')]),
    (release_target_id, "Release", [("SWIFT_COMPILATION_MODE", "wholemodule"), ("SWIFT_OPTIMIZATION_LEVEL", '"-O"')]),
]:
    out(f"\t\t{cfg_id} /* {cfg_name} */ = {{")
    out("\t\t\tisa = XCBuildConfiguration;")
    out("\t\t\tbuildSettings = {")
    for k, v in common_target + extra:
        out(f"\t\t\t\t{k} = {v};")
    out("\t\t\t};")
    out(f"\t\t\tname = {cfg_name};")
    out("\t\t};")
out("/* End XCBuildConfiguration section */")

# XCConfigurationList
out("/* Begin XCConfigurationList section */")
out(f"\t\t{project_config_list_id} /* Build configuration list for PBXProject \"{PRODUCT_NAME}\" */ = {{")
out("\t\t\tisa = XCConfigurationList;")
out("\t\t\tbuildConfigurations = (")
out(f"\t\t\t\t{debug_proj_id} /* Debug */,")
out(f"\t\t\t\t{release_proj_id} /* Release */,")
out("\t\t\t);")
out("\t\t\tdefaultConfigurationIsVisible = 0;")
out("\t\t\tdefaultConfigurationName = Release;")
out("\t\t};")
out(f"\t\t{target_config_list_id} /* Build configuration list for PBXNativeTarget \"{PRODUCT_NAME}\" */ = {{")
out("\t\t\tisa = XCConfigurationList;")
out("\t\t\tbuildConfigurations = (")
out(f"\t\t\t\t{debug_target_id} /* Debug */,")
out(f"\t\t\t\t{release_target_id} /* Release */,")
out("\t\t\t);")
out("\t\t\tdefaultConfigurationIsVisible = 0;")
out("\t\t\tdefaultConfigurationName = Release;")
out("\t\t};")
out("/* End XCConfigurationList section */")

out("\t};")
out(f"\trootObject = {project_id} /* Project object */;")
out("}")

PROJ.mkdir(parents=True, exist_ok=True)
(PROJ / "project.pbxproj").write_text("\n".join(lines) + "\n", encoding="utf-8")

# 生成共享 Scheme，使 xcodebuild 命令行与 GitHub Actions 可直接构建
scheme_dir = PROJ / "xcshareddata" / "xcschemes"
scheme_dir.mkdir(parents=True, exist_ok=True)
ref = f"""            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{app_target_id}"
               BuildableName = "{PRODUCT_NAME}.app"
               BlueprintName = "{PRODUCT_NAME}"
               ReferencedContainer = "container:{PRODUCT_NAME}.xcodeproj">
            </BuildableReference>"""
scheme = f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1500"
   version = "1.3">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
{ref}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{ref}
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
{ref}
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
"""
(scheme_dir / f"{PRODUCT_NAME}.xcscheme").write_text(scheme, encoding="utf-8")
print(f"Generated project.pbxproj with {len(swift_files)} Swift files and shared scheme")

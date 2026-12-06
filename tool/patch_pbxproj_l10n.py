import re
from pathlib import Path

p = Path("ios/Runner.xcodeproj/project.pbxproj")
text = p.read_text(encoding="utf-8")
if "AeroShrinkL10n.swift" in text:
    print("already patched")
    raise SystemExit(0)
locales = [
    "en",
    "vi",
    "es",
    "pt-BR",
    "fr",
    "de",
    "it",
    "ru",
    "zh-Hans",
    "zh-Hant",
    "ja",
    "ko",
    "ar",
    "hi",
    "id",
    "th",
    "tr",
    "pl",
]
assert len(locales) == 18


def hid(n: int) -> str:
    return f"D181{n:020X}"


info_refs = [hid(i + 1) for i in range(18)]
loc_refs = [hid(i + 19) for i in range(18)]
info_group = hid(40)
loc_group = hid(41)
info_build_runner = hid(42)
loc_build_runner = hid(43)
loc_build_share = hid(44)
l10n_ref = hid(45)
l10n_build_runner = hid(46)
l10n_build_share = hid(47)
shared_group = hid(48)
test_ref = hid(49)
test_build = hid(50)

build_files = [
    f"\t\t{info_build_runner} /* InfoPlist.strings in Resources */ = {{isa = PBXBuildFile; fileRef = {info_group} /* InfoPlist.strings */; }};",
    f"\t\t{loc_build_runner} /* Localizable.strings in Resources */ = {{isa = PBXBuildFile; fileRef = {loc_group} /* Localizable.strings */; }};",
    f"\t\t{loc_build_share} /* Localizable.strings in Resources */ = {{isa = PBXBuildFile; fileRef = {loc_group} /* Localizable.strings */; }};",
    f"\t\t{l10n_build_runner} /* AeroShrinkL10n.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {l10n_ref} /* AeroShrinkL10n.swift */; }};",
    f"\t\t{l10n_build_share} /* AeroShrinkL10n.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {l10n_ref} /* AeroShrinkL10n.swift */; }};",
    f"\t\t{test_build} /* AeroShrinkL10nTests.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {test_ref} /* AeroShrinkL10nTests.swift */; }};",
]

file_refs = []
for loc, ref in zip(locales, info_refs):
    file_refs.append(
        f"\t\t{ref} /* {loc} */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = {loc}; path = {loc}.lproj/InfoPlist.strings; sourceTree = \"<group>\"; }};"
    )
for loc, ref in zip(locales, loc_refs):
    file_refs.append(
        f"\t\t{ref} /* {loc} */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = {loc}; path = {loc}.lproj/Localizable.strings; sourceTree = \"<group>\"; }};"
    )
file_refs.append(
    f"\t\t{l10n_ref} /* AeroShrinkL10n.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AeroShrinkL10n.swift; sourceTree = \"<group>\"; }};"
)
file_refs.append(
    f"\t\t{test_ref} /* AeroShrinkL10nTests.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = AeroShrinkL10nTests.swift; sourceTree = \"<group>\"; }};"
)

info_children = "\n".join(
    f"\t\t\t\t{ref} /* {loc} */," for loc, ref in zip(locales, info_refs)
)
loc_children = "\n".join(
    f"\t\t\t\t{ref} /* {loc} */," for loc, ref in zip(locales, loc_refs)
)
variant = f"""\t\t{info_group} /* InfoPlist.strings */ = {{
\t\t\tisa = PBXVariantGroup;
\t\t\tchildren = (
{info_children}
\t\t\t);
\t\t\tname = InfoPlist.strings;
\t\t\tsourceTree = "<group>";
\t\t}};
\t\t{loc_group} /* Localizable.strings */ = {{
\t\t\tisa = PBXVariantGroup;
\t\t\tchildren = (
{loc_children}
\t\t\t);
\t\t\tname = Localizable.strings;
\t\t\tsourceTree = "<group>";
\t\t}};
"""
shared = f"""\t\t{shared_group} /* Shared */ = {{
\t\t\tisa = PBXGroup;
\t\t\tchildren = (
\t\t\t\t{l10n_ref} /* AeroShrinkL10n.swift */,
\t\t\t);
\t\t\tpath = Shared;
\t\t\tsourceTree = "<group>";
\t\t}};
"""


def replace_once(src: str, old: str, new: str, label: str) -> str:
    if old not in src:
        raise SystemExit(f"missing marker: {label}")
    return src.replace(old, new, 1)


text = replace_once(
    text,
    "/* End PBXBuildFile section */",
    "\n".join(build_files) + "\n/* End PBXBuildFile section */",
    "build files",
)
text = replace_once(
    text,
    "/* End PBXFileReference section */",
    "\n".join(file_refs) + "\n/* End PBXFileReference section */",
    "file refs",
)
text = replace_once(
    text,
    "/* End PBXVariantGroup section */",
    variant + "/* End PBXVariantGroup section */",
    "variants",
)
text = replace_once(
    text,
    "/* End PBXGroup section */",
    shared + "/* End PBXGroup section */",
    "groups",
)
text = replace_once(
    text,
    """\t\t\tchildren = (
\t\t\t\t9740EEB11CF90186004384FC /* Flutter */,
\t\t\t\t97C146F01CF9000F007C117D /* Runner */,
\t\t\t\tB20000020000000000000001 /* ShareExtension */,""",
    f"""\t\t\tchildren = (
\t\t\t\t9740EEB11CF90186004384FC /* Flutter */,
\t\t\t\t97C146F01CF9000F007C117D /* Runner */,
\t\t\t\t{shared_group} /* Shared */,
\t\t\t\tB20000020000000000000001 /* ShareExtension */,""",
    "root group",
)
text = replace_once(
    text,
    """\t\t\t\t74858FAD1ED2DC5600515810 /* Runner-Bridging-Header.h */,
\t\t\t\tC6B100010000000000000016 /* PrivacyInfo.xcprivacy */,
\t\t\t);
\t\t\tpath = Runner;""",
    f"""\t\t\t\t74858FAD1ED2DC5600515810 /* Runner-Bridging-Header.h */,
\t\t\t\tC6B100010000000000000016 /* PrivacyInfo.xcprivacy */,
\t\t\t\t{info_group} /* InfoPlist.strings */,
\t\t\t\t{loc_group} /* Localizable.strings */,
\t\t\t);
\t\t\tpath = Runner;""",
    "runner group",
)
text = replace_once(
    text,
    """\t\t\t\tC6B100010000000000000018 /* LifetimeEntitlementPolicyTests.swift */,
\t\t\t);
\t\t\tpath = RunnerTests;""",
    f"""\t\t\t\tC6B100010000000000000018 /* LifetimeEntitlementPolicyTests.swift */,
\t\t\t\t{test_ref} /* AeroShrinkL10nTests.swift */,
\t\t\t);
\t\t\tpath = RunnerTests;""",
    "test group",
)
text = replace_once(
    text,
    """\t\t\t\tC6B100030000000000000016 /* PrivacyInfo.xcprivacy in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
\t\tB200000B0000000000000001 /* Resources */ = {""",
    f"""\t\t\t\tC6B100030000000000000016 /* PrivacyInfo.xcprivacy in Resources */,
\t\t\t\t{info_build_runner} /* InfoPlist.strings in Resources */,
\t\t\t\t{loc_build_runner} /* Localizable.strings in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\tB200000B0000000000000001 /* Resources */ = {{""",
    "runner resources",
)
text = replace_once(
    text,
    """\t\t\t\tC6B100030000000000000017 /* PrivacyInfo.xcprivacy in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
/* End PBXResourcesBuildPhase section */""",
    f"""\t\t\t\tC6B100030000000000000017 /* PrivacyInfo.xcprivacy in Resources */,
\t\t\t\t{loc_build_share} /* Localizable.strings in Resources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXResourcesBuildPhase section */""",
    "share resources",
)
text = replace_once(
    text,
    """\t\t\t\tC6B100030000000000000015 /* LifetimeEntitlementPolicy.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
/* End PBXSourcesBuildPhase section */""",
    f"""\t\t\t\tC6B100030000000000000015 /* LifetimeEntitlementPolicy.swift in Sources */,
\t\t\t\t{l10n_build_runner} /* AeroShrinkL10n.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
/* End PBXSourcesBuildPhase section */""",
    "runner sources",
)
text = replace_once(
    text,
    """\t\t\t\tB20000030000000000000009 /* LivePhotoExtractor.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
\t\t97C146EA1CF9000F007C117D /* Sources */ = {""",
    f"""\t\t\t\tB20000030000000000000009 /* LivePhotoExtractor.swift in Sources */,
\t\t\t\t{l10n_build_share} /* AeroShrinkL10n.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\t97C146EA1CF9000F007C117D /* Sources */ = {{""",
    "share sources",
)
text = replace_once(
    text,
    """\t\t\t\tC6B100030000000000000018 /* LifetimeEntitlementPolicyTests.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t};
\t\tB20000090000000000000001 /* Sources */ = {""",
    f"""\t\t\t\tC6B100030000000000000018 /* LifetimeEntitlementPolicyTests.swift in Sources */,
\t\t\t\t{test_build} /* AeroShrinkL10nTests.swift in Sources */,
\t\t\t);
\t\t\trunOnlyForDeploymentPostprocessing = 0;
\t\t}};
\t\tB20000090000000000000001 /* Sources */ = {{""",
    "test sources",
)
text = replace_once(
    text,
    """\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t);""",
    """\t\t\tknownRegions = (
\t\t\t\ten,
\t\t\t\tBase,
\t\t\t\tvi,
\t\t\t\tes,
\t\t\t\tpt-BR,
\t\t\t\tfr,
\t\t\t\tde,
\t\t\t\tit,
\t\t\t\tru,
\t\t\t\tzh-Hans,
\t\t\t\tzh-Hant,
\t\t\t\tja,
\t\t\t\tko,
\t\t\t\tar,
\t\t\t\thi,
\t\t\t\tid,
\t\t\t\tth,
\t\t\t\ttr,
\t\t\t\tpl,
\t\t\t);""",
    "regions",
)

def quote_assignment(match: re.Match[str]) -> str:
    key = match.group(1)
    value = match.group(2)
    if "-" in value and not value.startswith('"'):
        return f"{key} = \"{value}\";"
    return match.group(0)


text = re.sub(r"(name|path) = ([^;\"]+);", quote_assignment, text)
text = text.replace("\t\t\t\tpt-BR,", '\t\t\t\t"pt-BR",')
text = text.replace("\t\t\t\tzh-Hans,", '\t\t\t\t"zh-Hans",')
text = text.replace("\t\t\t\tzh-Hant,", '\t\t\t\t"zh-Hant",')

p.write_text(text, encoding="utf-8")
print("pbxproj updated")

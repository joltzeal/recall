"""Validate the production dependency and rendering boundaries before integration."""
import json
import os
from pathlib import Path
import plistlib
import re
import sys

root = Path(__file__).resolve().parents[1]
allowed = {
    "RecallContracts": {"Foundation"},
    "RecallApp": {"SwiftUI", "RecallComposition", "RecallShell"},
    "RecallComposition": {"Foundation", "RecallContracts", "RecallPlatform"},
    "RecallShell": {"AppKit", "Carbon", "SwiftUI", "Observation", "ApplicationServices", "RecallContracts",
                    "RecallDesignSystem", "ServiceManagement", "UserNotifications"},
    "RecallDesignSystem": {"Foundation", "SwiftUI", "AppKit", "RecallContracts", "UniformTypeIdentifiers",
                           "AVFoundation", "AVKit", "PDFKit", "Quartz"},
    "RecallPlatform": {"Foundation", "GRDB", "RecallContracts", "Vision", "NaturalLanguage", "CryptoKit", "CommonCrypto", "LocalAuthentication", "Darwin", "PDFKit",
                       "ImageIO", "UniformTypeIdentifiers", "WebKit", "AVFoundation", "Speech", "Security", "Network",
                       "CoreBluetooth", "IOKit", "Observation", "OpenDirectory"},
}
source_roots = [root / "Sources", root / "plugins/credentials/Sources",
                root / "plugins/sites/Sources", root / "plugins/nexus-vault/Host"]
features = [p for tree in source_roots for p in tree.iterdir() if p.is_dir() and p.name not in allowed]
allowed["RecallComposition"].update(p.name for p in features)
for p in features:
    allowed[p.name] = {"Foundation", "GRDB", "RecallContracts", "RecallPlatform"}

# Keep native construction and the corresponding style policy together.
control_owners = {
    "Components/ActivitySignal.swift": r"\bstruct\s+RecallActivitySignal\b",
    "Components/AI.swift": r"\b(?:DocumentView|StreamedMarkdownView|SwiftStreamingMarkdown\.MarkdownView)(?:\.init)?\s*[(<{]",
    "NoteMarkdown.swift": r"\b(?:StructuredText|InlineText)(?:\.init)?\s*[(<{]",
    "Components/Gantt.swift": r"\bstruct\s+(?:GanttScale|GanttItem|RecallGantt)\b",
    "Components/History.swift": r"\bstruct\s+(?:RecallTrend|RecallHistoryStrip)\b",
    "Components/PalettePicker.swift": r"\bstruct\s+RecallPalettePicker\b|\b\w+\.swatches\b",
    "Components/DragArea.swift": r"\bNSCursor\.(?:resizeLeftRight|openHand|closedHand)\b",
    "Components/FilePanels.swift": r"\b(?:NSOpenPanel|NSSavePanel)\b|\b(?:fileImporter|fileExporter|fileMover)\s*\(",
    "Components/Fields.swift": (
        r"\b(?:TextField|SecureField|TextEditor)(?:\.init)?\s*[(<{]|\.\s*textFieldStyle\s*\("
        r"|\bPlainNoteView\.scrollableTextView\s*\("
    ),
    "Components/FormControls.swift": (
        r"\bDisclosureGroup(?:\.init)?\s*[(<{]|\.\s*(?:toggleStyle|disclosureGroupStyle)\s*\("
    ),
    "Components/Menus.swift": (
        r"\b(?:Picker|Menu)(?:\.init)?\s*[(<{]|\.\s*(?:pickerStyle|menuStyle|menuIndicator|contextMenu)\s*[({]"
        r"|\bRecallMenu\s*\(\s*\.icon\b|\bNSHostingMenu\b"
        r'|\bGlyph\(\s*"ChevronDown"'
    ),
    "Components/Presentation.swift": (
        r"\b(?:FloatingPanelSurface|Palette\.floating(?:Panel|Rim))\b"
        r"|\.\s*(?:popover|sheet)\s*\(|\bconfirmationDialog\s*\("
        r"|\balert\s*\(\s*(?:isPresented|item)\s*:|\balert\s*\([^{}]*?,\s*isPresented\s*:"
        r"|\bAlert(?:\.init)?\s*\("
    ),
    "Components/Toast.swift": (
        r"\bPalette\.toast\b|\.task\s*\(\s*id\s*:\s*(?:\w+\.)?(?:notice|toast)\b"
    ),
    "Components/Sounds.swift": r"\b(?:NSSound|AVAudioPlayer|AudioServicesPlaySystemSound|NSBeep)\b",
    "Components/RecallLoading.swift": r"\b(?:ProgressView|NSProgressIndicator)\b",
    "Components/GeneratedText.swift": r"\bstruct\s+(?:RecallSkeleton|RecallGeneratedText|TextReplacement)\b",
    "Components/Buttons.swift": (
        r"\.(?:onHover|onContinuousHover)\b|:\s*(?:Primitive)?ButtonStyle\b|\bstruct\s+RailHelp\b"
        r"|\b(?:Button|Label|Link)(?:\.init)?\s*[(<{]"
    ),
    "ScrollStyle.swift": r"\bshowsIndicators\s*:|\bNSScroller\b|\.scrollerStyle\s*=",
    "Theme.swift": (
        r"\b(?:withAnimation|NSAnimationContext)\b|\.\s*animation\s*\(|\bAnimation\.\w+\(|"
        r"\bImage(?:\.init)?\s*\(\s*(?:decorative\s*:\s*)?systemName\s*:|"
        r"\.\s*(?:help|scrollIndicators)\s*\(|\bFont\.system\s*\(|\.system\s*\(\s*size\s*:"
        r"|\.(?:systemFont|monospacedSystemFont)\s*\("
        r"|\.font\s*\(\s*(?:Font)?\.(?:system|body|caption2?|callout|headline|subheadline|footnote|largeTitle|title[23]?)\b"
    ),
}


def control_violations(relative, code):
    for owner, pattern in control_owners.items():
        if relative == owner:
            continue
        match = re.search(pattern, code)
        if match:
            line = code.count("\n", 0, match.start()) + 1
            yield f"{relative}:{line} use the shared controls in {owner}"
    native_controls = (
        r"\b(?:ContentUnavailableView|NSButton|NSTextField|NSSecureTextField|NSSearchField|NSComboBox|"
        r"NSPopUpButton|NSStepper|NSDatePicker|NSSwitch|NSAlert)(?:\.init)?\s*[(<{]"
    )
    if re.search(native_controls, code):
        yield f"{relative} use Recall controls or EmptyState for this content"
    if re.search(r"\b(?:DatePicker|Stepper)(?:\.init)?\s*[(<{]|\.(?:datePickerStyle\s*\(|toggleStyle\s*\(\s*\.checkbox\b)", code):
        yield f"{relative} use RecallDatePicker, RecallStepper or RecallCheckbox"
    if re.search(r'\b(?:Glyph|IconButton)\([^)]*"checkmark\.square(?:\.fill)?"', code):
        yield f"{relative} use RecallCheckbox or RecallCheckmark for selection"
    if re.search(r"\bGlyph\.mark\([^\n]*?\)\s*\.(?:foregroundStyle|background)\(", code):
        yield f"{relative} keep the shared Glyph.mark appearance for content icons"
    if relative != "Components/Buttons.swift" and re.search(r"\bPill\([^)]*\btab:\s*true", code):
        yield f"{relative} use RecallTab for navigation"
    if relative not in {"Components/Menus.swift", "Components/FormControls.swift"}:
        if re.search(r"\bToggle(?:\.init)?\s*[(<{]", code):
            yield f"{relative} use RecallCheckbox, RecallToggle or RecallMenuToggle"
    if relative != "Theme.swift":
        raw_color = (
            r"\b(?:NS)?Color(?:\.init)?\s*\(\s*(?:rgb\s*:|red\s*:|srgbRed\s*:|\.sRGB)"
            r"|\b(?:NS)?Color\.(?:black|white|red|green|blue|yellow|purple|orange|pink|gray)\b"
            r"|\.(?:foregroundColor|foregroundStyle|background|tint|fill)\(\s*\.(?:black|white|red|green|blue|yellow|purple|orange|pink|gray)\b"
        )
        if re.search(raw_color, code):
            yield f"{relative} use Palette in Theme.swift"
    if re.search(r"\.buttonStyle\s*\((?!\s*(?:FlatButton|Pill|PrimaryButton)\s*\()", code):
        yield f"{relative} use a shared button style in Components/Buttons.swift"
    if re.search(r"\.inputSurface\s*\(|\.vaultInput\s*\(", code):
        yield f"{relative} use a local field component with automatic focus feedback"
    if relative.startswith("Components/") or relative in {"Theme.swift", "ComponentGallery.swift"}:
        if re.search(r"\b(?:RecallContracts|Workbench|WorkspaceRecord|Workspace|FeatureLayout|UserDefaults|AppStorage|SceneStorage|EnvironmentObject)\b", code):
            yield f"{relative} pass values, bindings and actions into reusable controls"


def read_strings(path):
    entries = {}
    for number, line in enumerate(path.read_text().splitlines(), 1):
        match = re.fullmatch(r'("(?:[^"\\]|\\.)*") = ("(?:[^"\\]|\\.)*");', line)
        if not match:
            sys.exit(f"{path.name}:{number} invalid localization entry")
        key, value = map(json.loads, match.groups())
        if key in entries or not value.strip() or key.count("%@") != value.count("%@"):
            sys.exit(f"{path.name}:{number} duplicate, empty or mismatched localization")
        entries[key] = value
    return entries


failures = []
resources = root / "Sources/RecallContracts/Resources"
english = read_strings(resources / "en.lproj/Localizable.strings")
chinese = read_strings(resources / "zh-Hans.lproj/Localizable.strings")
if english.keys() != chinese.keys():
    failures.append("English and Simplified Chinese catalogs need identical keys")
metadata = plistlib.loads((root / "Packaging/Info.plist").read_bytes())
usage_keys = {key for key in metadata if key.endswith("UsageDescription")}
info_en = read_strings(root / "Packaging/en.lproj/InfoPlist.strings")
info_zh = read_strings(root / "Packaging/zh-Hans.lproj/InfoPlist.strings")
if info_en.keys() != info_zh.keys() or not usage_keys.issubset(info_en):
    failures.append("Localize the same permission descriptions in both InfoPlist.strings files")


def distribution_inputs():
    yield from (root / name for name in ("Package.swift", "Package.resolved", "README.md", "README.zh-CN.md"))
    for directory in ("Sources", "plugins", "Packaging", "Scripts", "Tests", ".github"):
        for folder, children, files in os.walk(root / directory):
            children[:] = [name for name in children if name not in {".build", ".swiftpm", "Releases"}]
            for name in files:
                path = Path(folder) / name
                if path.suffix in {".swift", ".py", ".json", ".sh", ".strings", ".plist", ".yml", ".yaml", ".recallplugin"}:
                    yield path

private_values = re.compile(
    r'/(?:Users|Volumes)/[^/"\n]+/[^/"\n]+/|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----'
    r"|(?:gh[pousr]_|github_pat_|sk-proj-)[a-zA-Z0-9_-]{20,}"
)
for path in distribution_inputs():
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if private_values.search(line):
            failures.append(f"{path.name}:{number} check for local paths or embedded credentials")

localized_literal = re.compile(r'L10n\.(?:text|searchTerms)\(("(?:[^"\\]|\\.)*")')
markdown_imports = {
    "RecallDesignSystem/NoteMarkdown.swift": {"Textual"},
    "RecallDesignSystem/Components/AI.swift": {"SwiftStreamingMarkdown"},
    "RecallDesignSystem/Theme.swift": {"SwiftStreamingMarkdown"},
}
for tree, path in sorted((tree, path) for tree in source_roots for path in tree.rglob("*.swift")):
    target = path.relative_to(tree).parts[0]
    code = path.read_text()
    for match in localized_literal.finditer(code):
        key = json.loads(match[1])
        if key not in english:
            line = code.count("\n", 0, match.start()) + 1
            failures.append(f"{path.name}:{line} missing localization")
    if target in {"RecallDesignSystem", "RecallShell", "RecallApp"}:
        for number, line in enumerate(code.splitlines(), 1):
            if line.lstrip().startswith("//"):
                continue
            remaining = localized_literal.sub("", line)
            # Persisted enum values and theme names are translated at display time.
            if re.search(r'\bcase \w+ = "', remaining):
                remaining = re.sub(r'\b\w+ = "([^"]+)"', lambda m: "" if m[1] in english else m[0], remaining)
            if path.name == "Theme.swift":
                remaining = re.sub(r'Self\("[a-z]+", "([^"]+)", surface:', lambda m: "" if m[1] in english else m[0], remaining)
            if path.name == "SettingsControls.swift":
                remaining = remaining.replace('(.chinese, "简体中文")', "")
            if path.name == "ProjectProfileEditor.swift":
                remaining = re.sub(r'\("[是否]", ', "", remaining)
            if re.search(r'"[^"\n]*[\u4e00-\u9fff]', remaining):
                failures.append(f"{path.name}:{number} localize interface text")
    for module in re.findall(r"\bimport\s+(?:(?:class|struct|protocol|enum|typealias|func|var|let)\s+)?(\w+)", code):
        if module in markdown_imports.get(path.relative_to(tree).as_posix(), set()):
            continue
        if module not in allowed.get(target, set()):
            failures.append(f"{path.name} imports {module} in {target}")
    if target == "RecallDesignSystem":
        relative = path.relative_to(tree / target).as_posix()
        failures.extend(control_violations(relative, code))
    elif target in {"RecallApp", "RecallShell"}:
        failures.extend(control_violations(f"{target}/{path.name}", code))
    elif re.search(r"\b(?:ProgressView|NSProgressIndicator)\b", code):
        failures.append(f"{path.name} bypasses the shared loading components in RecallLoading.swift")
    if target != "RecallDesignSystem":
        style = r"\b(?:Color|NSColor|NSFont|Font)\s*[.(]|\.(?:font|foregroundStyle|foregroundColor|tint|background|buttonStyle|preferredColorScheme|cornerRadius|shadow)\s*\("
        if re.search(style, code):
            failures.append(f"{path.name} defines a visual style outside RecallDesignSystem")
    if target in {"RecallApp", "RecallShell"}:
        if path.name == "WebNotices.swift" and re.search(r"\b(?:NSPanel|NSScreen|NSWindow|orderFrontRegardless)\b", code):
            failures.append("WebNotices.swift present collection actions in the workspace toast area")
        for feature in features:
            key = feature.name.removeprefix("Recall").lower()
            if re.search(r'["\']' + re.escape(key) + r'["\']', code):
                failures.append(f"{target} hardcodes {key}")
    if any(target == p.name for p in features):
        if re.search(r"\b(?:Process|URLSession|DatabaseQueue|DatabasePool|NSWorkspace|UserDefaults)\s*[.(]", code):
            failures.append(f"{path.name} bypasses host services")
if failures:
    sys.exit("\n".join(failures))
print(f"Recall boundaries OK ({len(allowed)} targets, {len(english)} localized strings)")

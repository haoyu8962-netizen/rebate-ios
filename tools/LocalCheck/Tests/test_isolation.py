"""APP-14 本机工程的声明与系统边界。只读检查，无第三方依赖。"""

import plistlib
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
MARKER = "com.couli.localchecks.fixture"


def swift_source(*sections):
    """忽略注释和普通字符串里的演示文字。此处只筛查常见的直接调用。"""
    comments_and_strings = re.compile(
        r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:\\.|[^"\\])*"', re.DOTALL
    )
    texts = []
    for section in sections:
        for path in sorted((ROOT / section).rglob("*.swift")):
            texts.append(comments_and_strings.sub(" ", path.read_text(encoding="utf-8")))
    return "\n".join(texts)


class LocalBoundaryTests(unittest.TestCase):
    def test_host_claims_only_the_sample_scheme(self):
        host = plistlib.loads((ROOT / "Host/Info.plist").read_bytes())
        schemes = [
            scheme
            for item in host["CFBundleURLTypes"]
            for scheme in item["CFBundleURLSchemes"]
        ]
        self.assertEqual(schemes, ["couli-local-sample"])
        self.assertFalse(host.get("LSApplicationQueriesSchemes"))
        self.assertFalse([key for key in host if key.endswith("UsageDescription")])
        declared = {item["UTTypeIdentifier"] for item in host["UTExportedTypeDeclarations"]}
        self.assertIn(MARKER, declared)
        for folder in ["Host", "Shared", "Echo"]:
            self.assertFalse(list((ROOT / folder).rglob("*.entitlements")), "样例不接入正式签名能力")

    def test_share_extension_does_not_advertise_general_content(self):
        info = plistlib.loads((ROOT / "Echo/Info.plist").read_bytes())
        ext = info["NSExtension"]
        self.assertEqual(ext["NSExtensionPointIdentifier"], "com.apple.share-services")
        rule = ext["NSExtensionAttributes"]["NSExtensionActivationRule"]
        self.assertIsInstance(rule, str)
        self.assertIn(MARKER, rule)
        self.assertNotRegex(rule, r"(?i)TRUEPREDICATE|public\.(text|url|image|data|item)")
        self.assertNotIn("CFBundleURLTypes", info)
        self.assertNotIn("LSApplicationQueriesSchemes", info)

    def test_paste_observation_uses_a_disposable_local_board(self):
        source = swift_source("Host", "Shared")
        self.assertRegex(source, r"\bUIPasteboard\b")
        if not re.search(r"\bUIPasteboard\s*\.\s*withUniqueName\b", source):
            self.assertRegex(source, r"\bUIPasteboard\s*\(\s*name\s*:")
            self.assertRegex(source, r"\bUUID\s*\(\s*\)")
        self.assertRegex(source, r"UIPasteboard\s*\.\s*remove\s*\(\s*withName\s*:")
        self.assertRegex(source, r"\.\s*detectPatterns\s*\(")
        for name in ["probableWebURL", "probableWebSearch", "links"]:
            self.assertRegex(source, rf"\.\s*{name}\b")

    def test_no_general_paste_or_external_input_controls(self):
        source = swift_source("Host", "Shared", "Echo")
        self.assertNotRegex(
            source,
            r"\.\s*general\b|\b(UIPasteControl|PasteButton|UITextField|TextField|"
            r"TextEditor|pasteDestination|onPasteCommand|detectValues|onDrop)\b",
        )
        self.assertNotRegex(swift_source("Echo"), r"\bUIPasteboard\b")
        if re.search(r"\bUIActivityViewController\s*\(", source):
            self.assertRegex(source, r"\.\s*copyToPasteboard\b")
            self.assertRegex(source, r"\.\s*excludedActivityTypes\b")

    def test_no_service_client_browser_or_system_launch(self):
        source = swift_source("Host", "Shared", "Echo")
        forbidden = [
            r"\b(URLSession|URLRequest|NSURLConnection|NWConnection|NWListener|"
            r"WKWebView|SFSafariViewController|ASWebAuthenticationSession)\b",
            r"\bimport\s+(Network|WebKit|SafariServices|AuthenticationServices|"
            r"CouliNetwork|Tracker|Alamofire|StoreKit)\b",
            r"\b(UIApplication|openURL|canOpenURL|WXApi|AlibcTradeSDK|KeplerApiManager)\b",
            r"\b(Link|ShareLink)\s*\(",
            r"\bextensionContext\s*\??\s*\.\s*open\s*\(",
        ]
        for pattern in forbidden:
            self.assertNotRegex(source, pattern)

    def test_local_results_exercise_the_existing_parsers_and_executor(self):
        source = swift_source("Host", "Shared")
        for symbol in [
            r"ClipboardClassifier\s*\.\s*classify",
            r"WebCodeCallbackParser\s*\.\s*parse",
            r"DeepLinkParser\s*\.\s*parse",
            r"TradeJumpExecutor",
        ]:
            self.assertRegex(source, rf"\b{symbol}\s*\(")
        self.assertRegex(swift_source("Echo"), r"\bLabShare\s*\.\s*receive\s*\(")


if __name__ == "__main__":
    unittest.main()

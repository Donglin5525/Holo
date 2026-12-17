#!/usr/bin/python3
"""HoloMac 隐私权限文案闸门。

背景（2026-12-15 事故）：HoloMac 目标编译了几乎整个 Holo/ 共享目录，
但 build settings 里只声明了麦克风文案、漏了 NSSpeechRecognitionUsageDescription，
HoloAI 对话点语音 → SFSpeechRecognizer.requestAuthorization → macOS TCC 直接 SIGABRT 杀进程。
这类崩溃源自工程配置而不是代码，grep `!`/fatalError 永远搜不到，只能靠配置级闸门。

规则：Mac 目标会编译到的源码里只要出现某个隐私 API，HoloMac 的 Debug 与 Release
两套 build settings 都必须声明对应的 INFOPLIST_KEY_*UsageDescription。
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRCROOT = os.path.dirname(HERE)
PBXPROJ = os.path.join(SRCROOT, "Holo.xcodeproj", "project.pbxproj")
SOURCE_DIRS = ["Holo", "HoloMac"]
MAC_CONFIG_IDS = {
    "Debug": "MAC000000000000000000000A",
    "Release": "MAC000000000000000000000B",
}

# API 正则 → macOS 上缺文案会被 TCC 直接杀进程的 Info.plist 键
API_RULES = [
    (r"SFSpeechRecognizer\b", "NSSpeechRecognitionUsageDescription"),
    (r"AVAudioEngine\(|AVAudioRecorder\(|requestAccess\(for:\s*\.audio\)", "NSMicrophoneUsageDescription"),
    (r"requestAccess\(for:\s*\.video\)|AVCaptureSession\(", "NSCameraUsageDescription"),
    (r"PHPhotoLibrary\.requestAuthorization", "NSPhotoLibraryUsageDescription"),
    (r"PHAssetChangeRequest|PHAssetCreationRequest", "NSPhotoLibraryAddUsageDescription"),
    (r"requestFullAccessToEvents|requestAccess\(to:\s*\.event", "NSCalendarsFullAccessUsageDescription"),
    (r"requestFullAccessToReminders|requestAccess\(to:\s*\.reminder", "NSRemindersFullAccessUsageDescription"),
    (r"CNContactStore\(\)", "NSContactsUsageDescription"),
    (r"CLLocationManager\(\)", "NSLocationWhenInUseUsageDescription"),
]


def mac_excluded_paths(pbx):
    """读取 Holo 目录对 HoloMac 目标的 membershipExceptions（这些文件不进 Mac 编译）。"""
    m = re.search(
        r'Exceptions for "Holo" folder in "HoloMac" target \*/ = \{.*?membershipExceptions = \((.*?)\);',
        pbx,
        re.S,
    )
    if not m:
        return set()
    return {x.strip().strip('",') for x in m.group(1).split("\n") if x.strip()}


def mac_declared_keys(pbx, config_id):
    start = pbx.index(f"{config_id} /*")
    end = pbx.index("name = ", start)
    return set(re.findall(r"INFOPLIST_KEY_(NS\w+UsageDescription)", pbx[start:end]))


def required_keys(excluded):
    required = {}
    for top in SOURCE_DIRS:
        base = os.path.join(SRCROOT, top)
        for root, _, files in os.walk(base):
            for name in files:
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(root, name)
                rel = os.path.relpath(path, base)
                if top == "Holo" and rel in excluded:
                    continue
                with open(path, encoding="utf-8") as fp:
                    text = fp.read()
                for pattern, key in API_RULES:
                    if re.search(pattern, text):
                        required.setdefault(key, os.path.relpath(path, SRCROOT))
    return required


def main():
    with open(PBXPROJ, encoding="utf-8") as fp:
        pbx = fp.read()
    required = required_keys(mac_excluded_paths(pbx))
    failures = []
    for config, config_id in MAC_CONFIG_IDS.items():
        declared = mac_declared_keys(pbx, config_id)
        for key, sample in sorted(required.items()):
            if key not in declared:
                failures.append(f"HoloMac {config} 缺 INFOPLIST_KEY_{key}（触发源码示例：{sample}）")
    if failures:
        sys.stderr.write(
            "error: Mac Privacy Keys Guard 未过——macOS 调隐私 API 而缺文案会被 TCC 直接杀进程：\n  "
            + "\n  ".join(failures)
            + "\n"
        )
        return 1
    print(f"Mac Privacy Keys Guard: {len(required)} 类隐私 API 文案齐全（Debug/Release）")
    return 0


if __name__ == "__main__":
    sys.exit(main())

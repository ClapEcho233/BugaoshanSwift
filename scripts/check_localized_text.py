#!/usr/bin/env python3
"""检查 SwiftUI helper 中 String -> Text 的漏斗和固定文案的英文键。"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "BugaoshanSwift"
# 这些参数是服务端内容、用户数据、错误描述或已经本地化的 String。
DATA_TEXT = {
    "BugaoshanSwift/Features/Academic/GradesPage.swift": {"statTile:value"},
    "BugaoshanSwift/Features/Academic/PlanCompletionPage.swift": {"statItem:value"},
    "BugaoshanSwift/Features/AuthUI/ScuResetPasswordPage.swift": {"channelRow:detail"},
    "BugaoshanSwift/Features/Campus/Balance/BalanceQueryPage.swift": {"statBlock:value"},
    "BugaoshanSwift/Features/Campus/Repair/RepairPage.swift": {"infoRow:value"},
    "BugaoshanSwift/Features/Campus/Passpoint/PasspointPage.swift": {"privacyRow:maskedValue"},
    "BugaoshanSwift/Features/Course/CourseGrid.swift": {"detailText:text"},
    "BugaoshanSwift/Features/Course/CourseDetailSheet.swift": {"infoRow:text"},
    "BugaoshanSwift/Features/Academic/ExamAndFitnessPages.swift": {"errorRow:message"},
    "BugaoshanSwift/Features/Campus/ServiceHall/ServiceHallPages.swift": {
        "infoRow:label", "infoRow:value",  # 服务端表单 schema 字段与值
        "statusChip:instStatus",  # 服务端状态，下面的派生结果单独处理
    },
}
REQUIRED_KEYS = {
    "必修 GPA", "加权平均分", "已修学分", "通过门数", "未通过",
    "已获学分", "已完成模块", "下一步", "发送验证码", "重置密码",
    "验证身份", "获取验证码", "短信", "邮箱", "查询中…",
    "主办方", "学时", "星级", "性质", "积分类型", "负责人",
    "时间", "报名时间", "地点", "联系人", "考表日历", "校历导出",
    "川大蓝", "松绿", "竹青", "绛紫", "珊瑚", "琥珀", "朱红", "墨灰",
    "身高/体重", "肺活量", "立定跳远", "坐位体前屈", "仰卧起坐",
    "引体向上", "50米跑", "800/1000米跑",
    "审批中", "草稿", "已完成", "请假申请",
}


def main():
    problems = []
    # 查找函数签名中的 String 形参，再检查其函数体是否直接传入 Text。
    signature = re.compile(r"\bfunc\s+(\w+)\s*\(([^)]*)\)\s*(?:async\s*)?(?:->\s*some\s+View)?\s*\{", re.S)
    parameter = re.compile(r"(?:_\s+)?(\w+)\s*:\s*String\b")
    for path in SOURCE.rglob("*.swift"):
        src = path.read_text()
        relative = path.relative_to(ROOT).as_posix()
        for match in signature.finditer(src):
            depth, end = 1, match.end()
            while depth and end < len(src):
                depth += (src[end] == "{") - (src[end] == "}")
                end += 1
            body = src[match.end():end]
            for name in parameter.findall(match.group(2)):
                if re.search(r"\bText\(\s*" + re.escape(name) + r"\s*\)", body):
                    if f"{match.group(1)}:{name}" not in DATA_TEXT.get(relative, set()):
                        problems.append(f"{relative}: {match.group(1)}({name}: String) -> Text({name})")
    strings = json.loads((SOURCE / "Localizable.xcstrings").read_text())["strings"]
    for key in sorted(REQUIRED_KEYS):
        unit = strings.get(key, {}).get("localizations", {}).get("en", {}).get("stringUnit", {})
        if not unit.get("value") or unit.get("state") != "translated":
            problems.append(f"缺少英文翻译: {key}")
    # 元组或预设数组的 String 不属于函数形参，单独守住这些转换点。
    for file, expression in {
        "Features/Campus/Ccyl/CcylPages.swift": "Text(LocalizedStringKey(label))",
        "Features/Profile/SettingsPages.swift": "Text(LocalizedStringKey(name))",
    }.items():
        if expression not in (SOURCE / file).read_text():
            problems.append(f"缺少固定字段本地化: {file}: {expression}")
    if problems:
        raise SystemExit("\n".join(problems))
    print("UI String 漏斗及英文键检查通过")


if __name__ == "__main__":
    main()

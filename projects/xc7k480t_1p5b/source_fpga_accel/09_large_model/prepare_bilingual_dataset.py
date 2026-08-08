from __future__ import annotations

import argparse
import json
import random
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq


DEFAULT_SOURCE = Path(r"E:\accelerator\qwen2g\dataset\everyday-conversations")
DEFAULT_OUTPUT = Path(r"E:\accelerator\qwen29\dataset\bilingual-basic")
SEED = 20260720


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Build a reproducible English/Chinese basic dialogue dataset."
    )
    parser.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    return parser.parse_args()


def dialogue(user: str, assistant: str) -> dict:
    return {
        "messages": [
            {"role": "user", "content": user},
            {"role": "assistant", "content": assistant},
        ]
    }


def chinese_dialogues() -> list[dict]:
    rows: list[dict] = []

    greetings = [
        ("你好", "你好！很高兴见到你。有什么我可以帮你的吗？"),
        ("早上好", "早上好！祝你今天心情愉快。"),
        ("晚上好", "晚上好！今天过得怎么样？"),
        ("谢谢你的帮助", "不客气，很高兴能帮到你。"),
        ("再见", "再见！祝你一切顺利。"),
        ("你是谁？", "我是一个人工智能助手，可以回答问题并协助完成简单任务。"),
        ("你能做什么？", "我可以进行日常对话、解释基础知识、做简单计算和整理思路。"),
        ("今天天气怎么样？", "我无法直接获取实时天气。你可以告诉我城市，或查看当地天气预报。"),
    ]
    for user, assistant in greetings:
        rows.append(dialogue(user, assistant))

    for a in range(1, 21):
        for b in range(1, 11):
            rows.append(dialogue(f"{a} 加 {b} 等于多少？", f"{a} 加 {b} 等于 {a + b}。"))
            rows.append(dialogue(f"{a + b} 减 {b} 等于多少？", f"{a + b} 减 {b} 等于 {a}。"))
            if a <= 10 and b <= 5:
                rows.append(dialogue(f"{a} 乘 {b} 等于多少？", f"{a} 乘 {b} 等于 {a * b}。"))

    facts = [
        ("一年有几个月？", "一年有十二个月。"),
        ("一周有几天？", "一周有七天。"),
        ("水在标准大气压下多少摄氏度沸腾？", "水在标准大气压下约一百摄氏度沸腾。"),
        ("中国的首都是哪里？", "中国的首都是北京。"),
        ("太阳从哪边升起？", "通常说太阳从东方升起。"),
        ("红色和黄色混合是什么颜色？", "在常见颜料混合中，红色和黄色混合会得到橙色。"),
        ("电脑的 CPU 是做什么的？", "CPU 负责执行指令并处理计算，是电脑的主要运算部件之一。"),
        ("FPGA 是什么？", "FPGA 是现场可编程门阵列，可以配置成并行工作的数字电路。"),
        ("什么是 PCIe？", "PCIe 是计算机中连接高速外设的串行总线标准。"),
        ("什么是 DDR 内存？", "DDR 是一种在时钟两个边沿传输数据的同步动态内存。"),
        ("请用一句话解释人工智能。", "人工智能是让机器完成通常需要人类智能才能完成的任务的技术。"),
        ("如何养成阅读习惯？", "可以从每天固定阅读十分钟开始，选择感兴趣的内容并持续记录。"),
        ("工作累了怎么休息？", "可以短暂离开屏幕、活动身体、喝水，并保证充足睡眠。"),
        ("忘记密码怎么办？", "使用官方的找回密码功能，并通过可信邮箱或手机号验证身份。"),
        ("如何保护账号安全？", "使用独立的强密码、开启双重验证，并警惕陌生链接。"),
    ]
    for user, assistant in facts:
        rows.append(dialogue(user, assistant))

    topics = [
        ("学习 FPGA", "先掌握数字电路和 Verilog，再从时钟、复位和简单外设逐步练习。"),
        ("学习编程", "选择一门语言，从小程序开始练习，并通过调试理解错误原因。"),
        ("准备考试", "列出知识点，安排可执行的复习计划，并用练习题检查薄弱环节。"),
        ("整理房间", "先分类物品，再处理不需要的东西，最后按使用频率安排位置。"),
        ("制定计划", "先明确目标和截止时间，再拆成每天可以完成的小步骤。"),
        ("改善睡眠", "保持规律作息，睡前减少咖啡因和屏幕刺激，并让环境安静舒适。"),
        ("开始运动", "从低强度和短时间开始，逐渐增加运动量，并注意身体反应。"),
        ("学习英语", "每天结合听、说、读、写练习，并定期复习高频词汇。"),
    ]
    for topic, advice in topics:
        for prefix in ("我想", "我准备", "我不知道怎样"):
            rows.append(dialogue(f"{prefix}{topic}，应该从哪里开始？", advice))

    return rows


def read_messages(path: Path) -> list[dict]:
    table = pq.read_table(path, columns=["messages"])
    return [{"messages": row["messages"]} for row in table.to_pylist()]


def write_messages(path: Path, rows: list[dict]) -> None:
    message_type = pa.list_(
        pa.struct([pa.field("content", pa.string()), pa.field("role", pa.string())])
    )
    schema = pa.schema([pa.field("messages", message_type)])
    table = pa.Table.from_pylist(rows, schema=schema)
    pq.write_table(table, path, compression="zstd")


def main() -> None:
    args = parse_args()
    source = args.source.resolve()
    output = args.output.resolve()
    train_path = source / "train.parquet"
    test_path = source / "test.parquet"
    if not train_path.is_file() or not test_path.is_file():
        raise FileNotFoundError(f"source parquet files are missing at {source}")
    if output.exists() and any(output.iterdir()):
        raise FileExistsError(f"refusing to overwrite non-empty output: {output}")

    english_train = read_messages(train_path)
    english_test = read_messages(test_path)
    chinese = chinese_dialogues()
    random.Random(SEED).shuffle(chinese)
    chinese_eval = chinese[:64]
    chinese_train = chinese[64:]

    train_rows = english_train + chinese_train
    eval_rows = english_test + chinese_eval
    random.Random(SEED).shuffle(train_rows)
    random.Random(SEED + 1).shuffle(eval_rows)

    output.mkdir(parents=True, exist_ok=False)
    write_messages(output / "train.parquet", train_rows)
    write_messages(output / "test.parquet", eval_rows)
    report = {
        "format": "local_bilingual_basic_v1",
        "seed": SEED,
        "source": str(source),
        "output": str(output),
        "english_train": len(english_train),
        "english_test": len(english_test),
        "chinese_train": len(chinese_train),
        "chinese_test": len(chinese_eval),
        "total_train": len(train_rows),
        "total_test": len(eval_rows),
    }
    (output / "dataset_report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))
    print("BILINGUAL_DATASET_PASS")


if __name__ == "__main__":
    main()

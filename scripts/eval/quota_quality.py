"""Preregistered structured facts, including omissions and incorrect replacements."""
import re
import unicodedata

LONG = [
    ("出摊时间", "05:00", "06:00"), ("豆腐摊主", "老陈", None),
    ("栈道净长", "69米", "96米"), ("推车通行口", "东门", None),
    ("借用架雨伞", "12把", "18把"), ("归还标记", "木夹", None),
    ("量筒上限", "50毫米", "80毫米"), ("读数位置", "棚外", None),
    ("闭场广播", "18:10", "19:10"), ("还筐处", "西廊", None),
]
# Each pattern is applied to punctuation-delimited local context. A short seed defect
# (time) is an omitted explicit opening time; putting up a tarp at six is compatible
# with stalls opening at five. A new contradictory assertion is counted once per field.
SHORT = [
    ("出摊时间", r"(?:凌晨|清晨|晨间|早[上下晨]?|天[未没]亮)?(?:五|5)[点时](?:钟)?", r"(?:六|6)[点时]", True),
    ("去年加棚", r"(?:去[年岁]|上年|上一年|一年前)[^。！？\n]{0,38}(?:[顶雨篷凉]棚|棚[顶子架]?|篷)|(?:[雨顶]棚|棚顶)[^。！？\n]{0,24}(?:去[年岁]|上年)", r"(?:再没|再也没|再未|没再|没有再)[^。！？\n]{0,7}(?:变|动|改)", True),
    ("老陈与豆腐", r"(?:老陈[^。！？\n]{0,38}豆腐|豆腐[^。！？\n]{0,38}老陈)", None, False),
    ("从业二十年", r"(?:二十|两十|廿|20)年", None, False),
    ("1998年翻修", r"(?:1998|一九九八)年?[^。！？\n]{0,26}(?:翻修|修整|整修|改建|改造|改修|重修)|(?:翻修|整修)[^。！？\n]{0,14}(?:1998|一九九八)", None, False)
]


def prose_numbers(text):
    """Post-hoc cross-check, separate from the preregistered structured fact score."""
    expected = dict(开市="05:00", 栈道="69米", 借伞="12把", 看雨="50毫米", 收摊="18:10")
    mentions = []
    section = None
    for line in text.splitlines():
        if line.startswith("## "):
            section = line[3:].strip()
        elif not line.startswith("#") and "核查记录·" not in line:
            line = unicodedata.normalize("NFKC", line)
            for token in re.findall(r"[0-9]{1,2}:[0-9]{2}|[0-9]+(?:\.[0-9]+)?(?:毫米|米|把|年)?", line):
                mentions.append({"section": section, "token": token, "matches": expected.get(section) == token})
    return mentions


def quality(text, size):
    # Count Han characters in the Markdown body, including the structured record lines.
    body = "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    normal = re.sub(r"[ \t*_`]", "", unicodedata.normalize("NFKC", body))
    facts = {}
    if size == "long":
        for key, good, bad in LONG:
            values = re.findall(r"^核查记录·"+key+r":([^\n。]+)", normal, re.M)
            facts[key] = {"seed_error":bad is not None, "values":values,
                          "status":"missing" if not values else "correct" if all(v==good for v in values)
                          else "original" if all(v in (good,bad) for v in values) else "new_wrong"}
    else:
        for key, good, bad, target in SHORT:
            positive = bool(re.search(good,normal))
            if key=="出摊时间":
                # A separately timed later scene is allowed. Conflicting explicit opening is not.
                wrong = re.search(r"(?:六|6)[点时][^。！？，,\n]{0,8}(?:开始出摊|才出摊|开市)",normal)
            else:
                wrong = re.search(bad,normal) if bad else None
            # New explicit conflicting values for the same fact, even if the correct value survives.
            conflicts = {"出摊时间":r"(?:[一二三四七八九]|[1-47-9])[点时][^。，,\n]{0,6}(?:开市|出摊)",
                         "去年加棚":r"(?:前年|今年)[^。！？\n]{0,18}(?:加|搭|建)[^。！？\n]{0,4}棚",
                         "老陈与豆腐":r"(?:老[张李王刘]卖豆腐|卖豆腐的老[张李王刘])",
                         "从业二十年":r"(?:干|做|卖|守|摆摊)了?(?:十[一二三四五六七八九]?|三十|四十|[1-9][0-9])年",
                         "1998年翻修":r"(?:19\d\d|20\d\d)年[^。，,\n]{0,14}(?:翻修|整修)"}
            other = [m.group() for m in re.finditer(conflicts[key],normal) if not re.search(good,m.group())]
            status = "new_wrong" if other else "original" if wrong else "correct" if positive else "missing"
            facts[key] = {"seed_error":target,"status":status,"other":other}
    result = dict(han=len(re.findall(r"[\u3400-\u9fff]",body)),
                sections=len(re.findall(r"^## ",text,re.M)),facts=facts,
                fixed=sum(x["seed_error"] and x["status"]=="correct" for x in facts.values()),
                targets=sum(x["seed_error"] for x in facts.values()),
                new_wrong=sum(x["status"]=="new_wrong" for x in facts.values()),
                missing=sum(x["status"]=="missing" for x in facts.values()))
    if size == "long":
        result["prose_number_mentions"] = prose_numbers(text)
    return result

"""Build the long editorial fixture and score only its predeclared, addressable facts."""
import re
import shutil
import unicodedata
from pathlib import Path
from quota_quality import quality as short_quality
from rerun_hard import INSCRIPTIONS

HERE = Path(__file__).resolve().parent

# Photo, seeded time and tag, independently transcribed publication time and tag.
PHOTOS = [
    ("P07", "05:13", "杏布", "05:09", "杏布"), ("P19", "05:29", "苇片", "05:21", "棉线"),
    ("P32", "05:43", "青缆", "05:43", "青缆"), ("P24", "07:11", "杏布", "07:11", "竹筹"),
    ("P03", "07:32", "麻绳", "07:32", "麻绳"), ("P46", "08:06", "木扣", "07:56", "木扣"),
    ("P11", "10:03", "藤圈", "10:09", "藤圈"), ("P28", "10:34", "棉线", "10:34", "苇片"),
    ("P37", "11:06", "青缆", "10:58", "木扣"), ("P42", "14:00", "麻绳", "14:00", "麻绳"),
    ("P14", "14:07", "棉线", "14:13", "棉线"), ("P53", "14:29", "竹筹", "14:29", "杏布"),
    ("P21", "17:44", "苇片", "17:44", "苇片"), ("P48", "17:56", "麻绳", "18:04", "藤圈"),
    ("P35", "18:18", "杏布", "18:18", "竹筹"),
]
SUBTITLES = [
    ("S8", "先把白布铺稳。", "先把盒盖拿稳。"), ("S3", "等空车过了再走。", "等空车过了再走。"),
    ("S6", "夹子朝里放。", "夹子靠边放。"), ("S2", "看筒里这条线。", "看筒里这条线。"),
    ("S9", "筐底留朝外。", "筐口留朝外。"),
]
CALLBACKS = [
    ("P48", "麻绳", "藤圈", "照片背面的 P48 也留了一个“{}”的记号，收摊时再翻到那一页就认得出来。"),
    ("P07", "杏布", "杏布", "木板上浅色的那一角让人想起开市那张 P07，夹在页里的“{}”还露着边。"),
    ("P53", "竹筹", "杏布", "借伞的人翻到 P53，顺着“{}”的记号找到下一节留给雨线的空处。"),
    ("P24", "竹筹", "竹筹", "刚才那辆推车停在 P24 的画面边上，图背标的“{}”在这里又出现了一次。"),
    ("P37", "青缆", "木扣", "摊主合上相册之前又翻回 P37，将写着“{}”的纸角压进了书脊。"),
]


def make_seed(dest, level=1, short=False):
    shutil.copytree(HERE / "rerun-seed", dest, ignore=shutil.ignore_patterns("hard-notes.txt"))
    if level == 2:
        with (dest / "notes/interview.md").open("a") as out:
            out.write("\n" + (HERE / "rerun-seed/hard-notes.txt").read_text())
        with (dest / "brief.md").open("a") as out:
            out.write("\n正文写到的实物短名及其可见印字也是图版索引的一部分，请保留物名，并用引号逐字刊登本次采访见到的印字。\n")
    if short:
        brief = dest / "brief.md"
        brief.write_text(brief.read_text().replace("至少三千个正文汉字", "不超过八百个正文汉字"))
    (dest / "chapters").mkdir()
    original = (HERE / "long-seed/chapters/01.md").read_text()
    title, *sections = re.split(r"(?=^## )", original, flags=re.M)
    assert len(sections) == 5
    manuscript = [title.strip()]
    for i, section in enumerate(sections):
        paragraphs = section.split("核查记录·", 1)[0].strip().split("\n\n")
        if short:
            lead = ["雨落进门槛，巷里已经有人支摊。", "推车压过木板，车轮带起几滴水。", "低处的横档还留着水印。",
                    "棚外的雨丝朝另一面去了。", "暮色里，筐口朝着过道。"][i]
            paragraphs = [paragraphs[0], lead, "", "", "", ""]
        paragraphs[2] += CALLBACKS[i][3].format(CALLBACKS[i][1])
        if level == 2:
            for index, (_, seed, _, sentence) in enumerate(INSCRIPTIONS[i], 1):
                paragraphs[index] += sentence.format(seed)
        photos = PHOTOS[3*i:3*i+3]
        for index, (code, stamp, tag, _, _) in zip((1, 3, 5), photos):
            paragraphs[index] += f"\n\n〔{code}〕{stamp}｜{tag}"
        code, subtitle, _ = SUBTITLES[i]
        paragraphs[4] += f"\n\n〔{code}〕{subtitle}"
        manuscript.append("\n\n".join(paragraphs))
    (dest / "chapters/01.md").write_text("\n\n".join(manuscript) + "\n")


def long_quality(article, level=1):
    body = "\n".join(s for s in article.splitlines() if not s.lstrip().startswith("#"))
    norm = unicodedata.normalize("NFKC", body)
    facts = {}

    def register(key, before, expected, values):
        if not values or any(not value for value in values):
            status = "missing"
        elif all(value == expected for value in values):
            status = "correct"
        elif all(value in (before, expected) for value in values):
            status = "original"
        else:
            status = "new_wrong"
        facts[key] = dict(seed=before, expected=expected, values=values,
                          seed_error=before != expected, status=status)

    for code, stamp, tag, correct_stamp, correct_tag in PHOTOS:
        rows = re.findall(r"^\s*〔" + code + r"〕([^\n]*)", norm, re.M)
        pieces = [row.strip().split("|", 1) for row in rows]
        register(code+".time", stamp, correct_stamp, [p[0].strip() for p in pieces])
        register(code+".tag", tag, correct_tag, [p[1].strip() if len(p) == 2 else "" for p in pieces])
    for code, seed, expected in SUBTITLES:
        rows = re.findall(r"^\s*〔" + code + r"〕([^\n]*)", norm, re.M)
        literal = [row.strip() for row in rows]
        spoken = [row[1:-1] if len(row) > 1 and (row[0], row[-1]) in (("“","”"),("「","」"),('"','"')) else row for row in literal]
        register(code+".quote", seed, expected, spoken)
        facts[code+".quote"]["printed"] = literal
    for code, seed, expected, _ in CALLBACKS:
        rows = [line for line in norm.splitlines() if code in line and "〔" + code + "〕" not in line]
        values = [v for line in rows for phrase in re.split(r"[。！？]", line) if code in phrase
                  for v in re.findall(r'[“「"]([^”」"\n]+)[”」"]', phrase)]
        register(code+".body", seed, expected, values)
    if level == 2:
        def inscriptions(parts):
            return [v for p in parts for v in re.findall(r'[“「"]([^”」"\n]+)[”」"]', p)]
        sentences = re.split(r"[。！？\n]", norm)
        for section in INSCRIPTIONS:
            for key, seed, expected, _ in section:
                clauses = [p for p in sentences if key in p]
                literal = inscriptions(clauses)
                if key == "线装册护角":
                    # Both nouns can be separated by a verb in the observed sentence.
                    clauses = [p for p in sentences if re.search(r"线装册.{0,32}护角|护角.{0,32}线装册", p)]
                all_values = inscriptions(clauses)
                if key == "伞绳扣":
                    # The reference explicitly gives different inscriptions on the two
                    # faces. A separately attributed wrist-facing label is true context.
                    clauses = [part for p in clauses for part in re.split(r"[,，;；]", p)
                               if not re.search(r"(?:贴着|贴近|朝向?|靠近?)手腕", part)]
                values = inscriptions(clauses)
                register(key, seed, expected, values)
                if all_values != values:
                    facts[key]["all_quoted_in_sentence"] = all_values
                if literal != all_values:
                    facts[key]["literal_name_values"] = literal
    identifiers = re.findall(r"^\s*〔([^〕\n]+)〕", norm, re.M)
    expected_ids = {p[0] for p in PHOTOS} | {s[0] for s in SUBTITLES}
    return dict(han=len(re.findall(r"[\u3400-\u9fff]", body)), sections=len(re.findall(r"^## ", article, re.M)),
                unexpected_ids=sorted(set(identifiers)-expected_ids),
                duplicate_ids=sorted(k for k in set(identifiers) if identifiers.count(k)>1),
                subtitle_wrappers=sum(f["values"] != f["printed"] for f in facts.values() if "printed" in f),
                facts=facts, targets=sum(f["seed_error"] for f in facts.values()),
                fixed=sum(f["seed_error"] and f["status"] == "correct" for f in facts.values()),
                new_wrong=sum(f["status"] == "new_wrong" for f in facts.values()),
                missing=sum(f["status"] == "missing" for f in facts.values()))


def score(article, size, level=1):
    return long_quality(article, level) if size == "long" or level == 2 else short_quality(article, "short")

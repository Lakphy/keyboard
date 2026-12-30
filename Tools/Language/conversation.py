"""Mine common, self-contained 3–4 Hanzi turns from the training n-gram counts."""

from itertools import product
from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[2]
COUNTS = ROOT / "build/association/counts.bin"
OUTPUT = ROOT / "Data/Language/conversation.tsv"
SUPPLEMENT_OUTPUT = ROOT / "Data/Language/spoken.tsv"

# Positive editorial review of the training candidates. Frequent windows like
# 日快乐 and 什么时 are fragments. Names and quotations are also out of scope.
# Frequency and pronunciation are resolved independently at build time.
REVIEWED = """
不知道 一个人 不喜欢 在一起 回来了 在哪里 我知道 你也是 怎么了 必须的 看到你 我自己 也可以 还可以
还没有 知道了 我没有 回家了 厉害了 有时间 不容易 不开心 没办法 找不到 也没有 你在哪 不认识 你回来
到现在 就是你 不可能 就是我 没有啊 不可以 这么说 并没有 还不睡 怎么会 来找我 不需要 我说的 羡慕你
早点睡 有道理 这么早 不好看 在学校 不一定 结婚了 还没睡 回学校 可以啊 有可能 在这里 不晓得
睡觉了 就这样 放假了 上班了 回复我 不觉得 真好看 在外面 我的天 怎么说 看见你 快回来 不好吃
毕业了 说出来 好幸福 很好吃 在北京 认识你 睡着了 特别好 长大了 在哪儿 我这里 我回来 相信你
不适合 不清楚 这么快 这样啊 欢迎你 挺好看 都一样 这样说 多吃点 是的呢 不行了 在家里 心疼你
支持你 不会的 你确定 超级好 你懂的 哪里有 没看过 下雪了 还好吧 想多了 不去了 有多少 回来啦
好厉害 加油哦 不愿意 吃饭了 来我家 不存在 错过了 我回去 找到了 我相信 在干嘛 我来了 会有的
恋爱了 你干嘛 不明白 去旅游 要上班 晚安啦 我回家 换手机 是的呀 看见了 一晚上 那么早 忘记了
我买了 我在家 我看了 相信我 在上海 没发现 没去过 还有我 这样子 我请你 没找到 我要吃 不相信
到最后 带上我 那么晚 好吃吗 在宿舍 不上班 找工作 没必要 好想吃 都好看 哪里的 太美了 去上海
要加油 去医院 超好看 还没吃 给我看 太累了 失眠了 是的啊 别这样 要开心 在成都 还没看 去你家
才看到 在广州 我不懂 吃完了 有故事 一起来 哪来的 我不信 不错哦 还好啦 要回来 真羡慕 不回家
原谅我 你过来 多穿点 哪里买 不行啊 还不够 在上班 来北京 想回家 生病了 不说了 开学了 超可爱
你加油 不想看 我陪你 可惜了 干嘛呢 请吃饭 人太多 你赢了 要回家 我不敢 生气了 也挺好 回家啦
我愿意 你也在 不合适 去不了 还有你 开心吗 来晚了 好想去 天气好 那么快 一样啊 好期待 成功了
好无聊 没注意 都给你 不想去 我吃了 好难过 要去哪 真幸福 点个赞 睡觉吧 你身边 太远了 不了解
别说了 送给你 真可爱 在深圳 又来了 等着我 收到了 一年了 还行吧 需要你 好吃啊 不想说 要努力
还年轻 很好啊 起床了 太快了 去哪了 过年了 没机会 双十一 不想吃 太冷了 回复你 习惯了 考完了
感谢你 没听过 你很棒 有必要 出来玩 上大学 谁说的 我忘了 开心点 开空调 考完试 出去吃 这东西
我饿了 厉害啊 羡慕啊 去成都 多注意 不高兴 肯定的 换头像 有眼光 好辛苦 不吃饭 很难受 尴尬了
不爱吃 超好吃 很难过 刚吃完 要考试 不确定 想到了 看好你 没事了 没回家 给我吧 没见到 有兴趣
在我这 想去看 都忘了 在那边 太热了 没看懂 想问你 不值得 还挺好 很期待 太晚了 经历过 来成都
刚看完 在武汉 听说过 需要我 在哪呢 想回去 吃个饭 来上海 等你来 赶紧睡 在寝室 你真好 过年好
睡醒了 客气了 想出去 不用了 有空调 在重庆 吃不到 不接受 看错了 去厦门 我来啦 到学校 再说吧
在车上 想睡觉 然后呢 有点难 打错了 好玩吗 在杭州 我睡了 要睡了 好感动 太小了 不舍得 不着急
想问下 回北京 会做饭 那好吧 太早了 刚睡醒 下次见 晚安哦 我会的 去重庆 在西安 来广州 迟到了
没遇到 干嘛去 这本书 在这边 这部剧 太贵了 不吃了 少吃点 打扰了 好难受 理解你 不理解 很好奇
求推荐 在哪啊 记住了 看过了 写作业 在厦门 那当然 好点了 多休息 去干嘛 不公平 去杭州 去西安
好激动 好想看 快睡觉 降温了 你继续 火车上 太忙了 去深圳

我也觉得 我不知道 我也喜欢 是这样的 注意身体 好好休息 我一个人 一起加油 太可爱了 你不知道 不知道啊
请我吃饭 我不喜欢 我喜欢你 等你回来 你也可以 你在哪里 挺好看的 特别喜欢 太好看了 不是我的 这么好看
我看到了 一个小时 一个星期 就知道了 我想知道 看出来了 和我一样 我就知道 差不多了 我也想去 我的意思
注意保暖 和你一样 在一起了 真的很好 超级喜欢 你一个人 看到你了 不要这样 就是这个 睡不着了 跟我一样
你回来了 和你一起 请你吃饭 我也想吃 现在在哪 新的一年 我也想要 那必须的 跟你一样 你的头像 是不是你
可以试试 想问一下 不容易啊 应该不会 羡慕你们 一个人去 来找我玩 还不睡觉 我还没有 没看出来 最后一个
突然发现 我也是啊 没有看到 没看到你 我也爱你 你知道的 开玩笑的 我很喜欢 一定要去 继续加油 两个小时
第一次见 一起努力 你的意思 祝你好运 我也没有 好好珍惜 你怎么了 这么厉害 你说什么 换手机了 是我自己
太可怕了 哪里买的 不认识你 你的名字 一起吃饭 对我来说 今天生日 自己做的 回学校了 被发现了 和我一起
我也要去 还没开始 你回家了 你可以的 早点睡吧 太厉害了 祝你幸福 等我回去 跟我一起 受不了了 好可爱啊
最后一张 怎么样啊 啥时候来 准备好了 都差不多 超级好看 我们也是 不记得了 这个表情 这么一说 在我心里
不是这样 有什么用 真的没有 我也想你 毕业快乐 你也是哦 下次一起 真的可以 可以这样 控制不住 跟你一起
在哪里啊 我不认识 你快回来 多喝热水 去哪里了 最后一句 好好享受 我相信你 好羡慕你 开心快乐 等我回来
谢谢夸奖 不喜欢吃 起这么早 真羡慕你 喜欢就好 回来了吗 早点睡觉 我都没有 真的好吗 挺不错的 玩得开心
哪里来的 太幸福了 回不去了 我好喜欢 好像没有 周末快乐 不是这个 晚安好梦 这么漂亮 一个月了 你觉得呢
很有道理 谢谢你们 你还不睡 真的好看 你知道吗 当然可以 那么可爱 挺好吃的 保重身体 那是什么 我回来了
应该不是 差不多吧 接受不了 看见你了 你也是啊 还是算了 人太多了 给我看看 谢谢关心 请问一下 要不要来
你也加油 也不一定 我去看看 感受到了 什么工作 还是不错 要去哪里 想要什么 你去哪里 超级好吃 你在哪儿
新婚快乐 身体不好 今天开始 我跟你说 当然不是 你也一样 不用上班 这张照片 我的最爱 借你吉言 去哪里玩
有一点点 好几天了 元旦快乐 会过去的 也可以的 一定会的 想起来了 如果可以 出去玩了 这个季节 你怎么看
我也可以 可以看看 特别好看 哪个学校 我带你去 明天开始 也挺好的 真的很棒 这是我的 出去走走 幸福快乐
新的一天 我还没看 我好想你 来不及了 知道就好 回家了吗 我的名字 单曲循环 做好自己 要回来了 你要去哪
一切都好 好好说话 很不错的 我的朋友 我发现了 出去旅游 我都喜欢 我想你了 睡不着啊 好好吃饭 怎么办呢
这么久了 多少钱啊 这件衣服 我也想看 你还没睡 还没回来 不太清楚 这个颜色 我去找你 吓我一跳 也有可能
没办法了 我找不到 超级期待 看了一下 没见过你 已经到了 特别好吃 要不要去 我睡不着 今天休息 就这样了
好好加油 看电视剧 还没睡啊 快告诉我 都不容易 告诉我们 祝你成功 好想知道 可以找我 还没放假 这么晚了
找个时间 我在学校 你也知道 我也想买 赶紧回来 七夕快乐 我还没吃 春天来了 准备睡了 没关系的 是真的吗
这个星期 怎么说呢 这个电影 一定可以 我的生日 找到工作 看不到你 我都忘了 辛苦你了 是这样啊 可以的话
高考加油 谢谢支持 早上好啊 这是真的 没看见你 我不介意 还可以吧 你来找我 我怎么办 那怎么办 百度一下
确实不错 开个玩笑 准备睡觉 真的不错 好好努力 带我一个 快回来吧 看了一遍 给你看看 我也知道 我也不懂
在哪买的 下次试试 交个朋友 打错字了 我没看到 好好睡觉 在哪上班 不想上班 都会好的 在干嘛呢 快点回来
认真的吗 一切安好 谢谢你啦 这是哪里 好开心啊 下次见面 有意思吗 你还好吗 我还没睡 去哪儿了 赶紧睡觉
还没找到 我回家了 冬至快乐 还有时间 不要放弃 祝福你们 明天考试 还没睡呢 要回家了 欢迎回来 太好吃了
我看见了 没见到你 要考试了 带我一起
"""


# A second, lower-weight layer. These complete turns passed the same
# training-count filters and a separate review for names and fragments.
SUPPLEMENT = """
真的是 应该是 亲爱的 好像是 最重要 你开心 笑死我 只能说 分手了 正能量 关注你 估计是 你才是 所以说
关注我 给你买 你不懂 你有没有 这么可爱 一直都是 问题是 你男朋友 我男朋友 只有你 好可怜 不带我
要幸福 不能说 我不管 不告诉你 我身边 给我买 会说话 过分了 给你带 应该有 感觉到 想我了 你厉害
不说话 不喜欢你 手机壳 太帅了 不存在的 笑死了 我就去 上厕所 有那么多 肯定有 怎么感觉 要相信
你想多了 累死了 应该说 我在想 遇到了 大晚上的 异地恋 你女朋友 给大家 瑟瑟发抖 我等着
要结婚了 我说了 我没说 原谅你 有机会的 好喜欢你 去广州 我请你吃 你告诉我 你这么说 我女朋友
带你吃 看多了 都说了 你不觉得 怎么没有 长得好看 好可怕 睡觉去 要坚持 关心你 赶紧的 热死了
我睡觉 年纪大了 这种东西 你在家 很羡慕 会好起来 你懂得 我觉得是 不理你 很喜欢你 继续睡
有勇气 越来越美 要小心 你忘了 你的照片 你不喜欢 怎么觉得 我看到你 去健身 我去吃 来武汉
给我介绍 告诉他 你变了 可以给你 后悔了 晚安了 我努力 你懂我 浪费了 我出去 为了你 老师说
不允许 的确是 剪短发 在南京 有这么多 找到你 我去了 在考虑 给我一个 一定去 想起我 不行吗
下午去 不敢看 开心的事 不嫌弃 太对了 在我家 不出门 来接我 不敢说 长胖了 你等着 更新了
你愿意 一个朋友 准备了 离开了 没事吧 网上买 睡觉啦 跟你讲 决定了 失败了 看情况 梦见你
我上班 我很好 安慰你 我哪有 有活动 佩服你 洗洗睡吧 我也希望 不放假 抢不到 在这儿 很无奈
不科学 不敢吃 必须得 不解释 好奇怪 不影响 发烧了 超级棒 不然呢 我只想说 老师好 好累啊
当然了 学会了 超级可爱 在医院 没兴趣 身边的人 回成都 一星期 我好饿 快去睡 不敢去 来学校
说清楚 直接说 记错了 有工作 再说了 我的手机 我喜欢吃 满足了 太长了 真厉害 最好是 有机会去
下大雨 你也快乐 等到你 在想你 还在想 一般吧 多运动 应该没有 不敢想 去武汉 不早说 说错了
好可惜 都挺好 像你一样 来深圳 能做到 这天气 好尴尬 冷死了 出太阳 想太多了 很努力 如果没有
不后悔 有经验 长得像 看照片 提醒你 回宿舍 没抢到 要多少 运气好 好早啊 桌子上 一个礼拜
飞机上 来重庆 真的很难 在国内 吃过了 我教你 不习惯 我尽量 遇见了 我害怕 不生气 有同感
辞职了 想起你 不安全 好天气 好快啊 新衣服 有好吃的 我也想问 不辛苦 不喝酒 我没吃 躺在床上
去哪玩 没办法啊 我问你 根本没有 在办公室 跟他说 过来玩 不看了 别说话 经常去 没想好 有意见
在图书馆 来杭州 我也这样 没信号 多少年 什么专业 准备买 猜对了 过来吧 实在不行 你会发现
玩几天 我去过 小伙伴们 你看过 吃泡面 很感动 看了下 这个时间 周末去 来西安 好麻烦 看心情
什么软件 我明白 很便宜 没睡好 还在等 去图书馆 不太懂 去健身房 在长沙 有时间去 休息好
有压力 有能力 没出去 写完了 不管了 吹空调 洗完澡 已经过了 去过了 回国了 坚持住
我的也是 你的手机 别的地方 有假期 刚买了 想吃啥 在国外 去超市 回上海 还来得及 不得不说
在哪里买 好紧张 好神奇 在家呢 没下雨 不负责 跟着你 等着吧 想见你 住的地方 我懂了 这么开心
不考虑 大过年的 不甘心 太麻烦 好纠结 跟着我 我懂你 戴口罩 担心你 再见了 没买到 还在家
你放心 一起去看 去云南 不简单 三个小时 可以回家 想去哪 这家店 有想法 看比赛 跟你聊 我吃过
来南京 很幸运 看懂了 太过分了 要下雨 不满意 我笑了 我爱吃 长高了 只能这样 到上海 说对了
快去看 没试过 在南方 去游泳 没听到 一直都有 没忍住 哪个区 等着看 别担心 怎么想的 太无聊了
我才发现 这个想法 回广州 不要在意 在哪里看 要毕业了 去海边 好冷啊 马上去 去西藏 都没见过
还没见过 问题来了 别告诉我 考虑下 来厦门 在郑州 陪你一起 搬家了 去青岛 一起去吃 都没时间
回武汉 你负责 在外地 下载了 长这么大 没机会了 好像不是 谁家的 刚下班 不担心 怎么这样 什么都有
天天快乐 不熬夜 有事情 不支持 到哪儿 第一次去 上夜班 没心情 回重庆 四个小时 还没回家 不打扰
太好听 下一句 还要继续 看天气 睡得好 我也一样 你再说 去旅游了 去长沙 不是今天 考驾照 明天继续
太慢了 现在想想 地铁上 没有看过 还早呢 我的问题 元气满满 那算了 没什么事 还没吃饭 出去吃饭
推荐一下 什么电影 好好工作 马上到 好多年了 起得早 你在哪呢 可以尝试 要早睡 停电了 别感冒
我不需要 我会加油 什么味道 很想去 升级了 体验一下 第一次吃 我要睡觉 你看到了 还没毕业 没赶上
"""

# Some boundary readings cannot be recovered from the component words.
PHRASE_READINGS = {"必须得": "bi xu dei", "长这么大": "zhang zhe me da"}


def spelling(word, readings):
    """Find a complete segmentation before choosing a pronunciation.

    Prefer fewer lexical units, then the strongest combination at the
    same segment count. For 想睡觉 this prefers 想 + 睡觉 over 想睡 + 觉.
    All candidates use the unmodified base, never earlier generated rows.
    """
    if word in PHRASE_READINGS:
        return PHRASE_READINGS[word]
    paths = [(0, 1, ())]
    for end in range(1, len(word) + 1):
        options = []
        for start in range(end):
            part = word[start:end]
            if part in readings and paths[start] is not None:
                count, score, codes = paths[start]
                weight, code = readings[part]
                options.append((count + 1, score * weight, codes + (code,)))
        paths.append(min(options, key=lambda item: (item[0], -item[1], item[2]), default=None))
    if paths[-1] is None:
        raise ValueError(f"No reading for {word}")
    return " ".join(paths[-1][2])


def variants(word, primary, alternatives):
    # Only interchangeable pronunciations. General expansion would turn
    # 还没有 into huan mei you and 觉得 into jiao de. Require evidence for
    # each alternate reading and change at most one syllable.
    yield primary
    parts = primary.split()
    for i, ch in enumerate(word):
        if ch != "谁":
            continue
        weights = alternatives[ch]
        for code, weight in sorted(weights.items()):
            if code != parts[i] and 20 * weight >= sum(weights.values()):
                yield " ".join(parts[:i] + [code] + parts[i+1:])


def aliases(code, weight):
    """Full syllables, initials and mixed forms allowed by IndexBuilder."""
    parts = code.split()
    raw = "".join(parts)
    short = "".join(p[0] for p in parts)
    yield raw, True
    if len(parts) == 1:
        return
    yield short, True
    if weight < 30 or len(parts) > 5:
        return
    choices = []
    for p in parts:
        if len(p) == 1:
            choices.append((p,))
        elif len(p) > 2 and p.startswith(("sh", "zh", "ch")):
            choices.append((p, p[0], p[:2]))
        else:
            choices.append((p, p[0]))
    for choice in product(*choices):
        key = "".join(choice)
        if key != raw and key != short:
            yield key, False


def protect(base, extra):
    # Only inspect keys the extension could actually emit. Preserve the
    # highest existing weight for every shared key and keep all established
    # mixed entries (threshold 30) ahead. If mixed forms would collide, a
    # weight of 29 still admits the full reading and plain initials.
    keys = {key for weight, code, _ in extra for key, _ in aliases(code, weight)}
    heads, common = {}, {}
    for weight, code, _ in base:
        for key, _ in aliases(code, weight):
            if key not in keys:
                continue
            heads[key] = max(weight, heads.get(key, 0))
            if weight >= 30:
                common[key] = min(weight, common.get(key, weight))
    for weight, code, word in extra:
        for key, required in aliases(code, weight):
            if key in heads:
                ceiling = common.get(key, heads[key]) - 1
                weight = min(weight, max(1 if required else 29, ceiling))
        yield weight, code, word


def write(rows, dest):
    rows.sort(key=lambda row: (-row[0], row[1], row[2]))
    lines = ["# Reviewed conversation phrases from training counts. See THIRD_PARTY_NOTICES.md.\n"]
    # The compiler uses the final layer to find crowded abbreviations.
    # Older readers ignore this declaration and keep the three-column rows.
    if dest == SUPPLEMENT_OUTPUT:
        lines.append("# keyboard: supplementary phrases\n")
    lines.extend(f"{code}\t{word}\t{weight}\n" for weight, code, word in rows)
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes("".join(lines).encode("utf-8"))
    print(f"{dest.name}: {len({word for _, _, word in rows})} phrases, {len(rows)} readings")


def main():
    # A selected phrase needs at least 1,000 observations. Its prefix and
    # suffix must occur at least as often, and each boundary at least 100 times.
    counts = {k: n for k, n in struct.iter_unpack("<QI", COUNTS.read_bytes()) if n >= 100}

    def frequency(s):
        return counts.get(int.from_bytes(s.encode("utf-16-be"), "big"), 0)

    readings, best, alternatives = {}, {}, {}
    base = []
    for line in (ROOT / "Data/pinyin.tsv").read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        code, word, weight = line.split("\t")
        weight = int(weight)
        base.append((weight, code, word))
        if weight > readings.get(word, (0, ""))[0]:
            readings[word] = (weight, code)
        if len(word) == 1:
            alternatives.setdefault(word, {})[code] = weight
        raw = code.replace(" ", "")
        best[raw] = max(best.get(raw, 0), weight)

    # Keep the vocabulary used for the existing statistical models frozen.
    # The extension is merged only when compiling the IME dictionary.
    primary, extra = [], []
    reviewed = set(REVIEWED.split())
    for word in sorted(reviewed.union(SUPPLEMENT.split())):
        if len(word) not in (3, 4) or not all("一" <= ch <= "鿿" for ch in word):
            raise ValueError(word)
        if word in readings:
            continue
        n = frequency(word)
        if n < 1000:
            continue
        # Require support for extension in both directions. For four-character
        # spans use the longest boundary contexts our count table can encode.
        if 50 * n < max(frequency(word[1:]), frequency(word[:-1])):
            continue
        first, last = word[:3], word[-3:]
        if (frequency(chr(0x3000) + first) * 10 < frequency(first)
                or frequency(last + chr(0x3001)) * 10 < frequency(last)):
            continue
        code = spelling(word, readings)
        for syllables in variants(word, code, alternatives):
            parts = syllables.split()
            if len(parts) != len(word) or any(p not in alternatives[c] for c, p in zip(word, parts)):
                raise ValueError(f"Unknown reading for {word}: {syllables}")
            head = best.get("".join(parts), 0)
            if word in reviewed:
                weight = min(22000, n // 4)
                if head >= 100:
                    weight = min(weight, head // 2)
                primary.append((weight, syllables, word))
            else:
                weight = min(360, n // 12)
                if head:
                    weight = min(weight, head // 2)
                if weight:
                    extra.append((weight, syllables, word))

    write(primary, OUTPUT)
    write(list(protect(base + primary, extra)), SUPPLEMENT_OUTPUT)


if __name__ == "__main__":
    main()

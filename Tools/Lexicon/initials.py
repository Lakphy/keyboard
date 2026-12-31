"""Generate the spelling supplement for contextual, whole-word initials.

Use Python 3.9+ and pyarrow 20 after corpus.py and articles.py. With --fetch,
download missing public dictionaries to the working directory. Otherwise use
the supplied directory, the archived inputs, or the local build/v5lex directory.
"""
from argparse import ArgumentParser
from hashlib import sha256
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory

from build import download
import domains
from local_inputs import local_path

ROOT = Path(__file__).resolve().parents[2]
TABLE = ROOT / 'Data/Language/initials.tsv'
FREQUENCIES = local_path('build/association/counts.bin')

# THUOCL (MIT), same release as domains.py. Thresholds refer to document
# frequencies in the individual source collections, not to usage as an IME.
EXTRA = {
    'animal': 'bcdc95a32fe713d4bc32957ae26174e3b464908e318e821c9abb295e90249145',
    'car': '58ffd756b89e8574852bc72c254276a1d7fa8821342eb3cbf3be73ca33ab921c',
    'diming': 'ca5574399da5750a2c36dc373f36e31a66ed1f8a4b21646df6ca44ec0b888d89',
    'food': '084caa96ad4f976720003e9420097ba7cb5ddbb17f9f8c8f76bc4b8e0cc777fd',
    'law': '8ef1a5f41052ac95dedde88b167c5031a43b3e0211bf128b6125736cc76ef7b2',
    'lishimingren': 'd0e5094016e6db8c55d363dc022f48f7b1753cf6d07e216f63cf522ce8e53605',
}
THRESHOLDS = {
    'IT': 80, 'caijing': 100, 'chengyu': 10, 'medical': 180,
    'animal': 100, 'car': 150, 'diming': 120, 'food': 60, 'law': 120, 'lishimingren': 180,
}

# Reviewed additions from common LCCC segments, confirmed against the same
# training counts as conversation.py. Keep names, interjections and truncated
# phrases out of the highest frequency bands.
CHAT = """
男神 博主 艾特 扎心 网红 同款 学霸 老铁 男票 卖萌 闺蜜 美颜 脱单 基友 取关
天呐 超爱 吐槽 讲真 傲娇 素颜 没课 好萌 妥妥 辣条 给力 求带 男主 同问 高冷
超棒 心塞 爱豆 跨年 安卓 挂科 剧透 逆袭 官宣 酷炫 执念 名媛 战狼 泪奔 杠精
碰瓷 炫酷 众筹 增肌 漫展 凤爪 翘课 侧颜 柴犬 狂魔 撞衫 牛腩 壁咚 毒舌 红毯
匡威 芋圆 姜茶 淤青 炉石 逐梦 非酋 弃疗 卧蚕 右拐 牵绳 飘窗 柯基 迷笛
菌菇 行程 期待值 伤不起 奚梦瑶 赵丽颖 优衣库 皮卡丘 皮皮虾 二次元
考驾照 周末好 小苹果 有福气 老干妈 小星星 香奈儿 小猫咪 阴阳师 热不热
路人甲 违和感 蓝精灵 牛肉丸 即视感 既视感 美如画 戴牙套 烦不烦 龙凤胎
双肩包 秋刀鱼 蓝月亮 牛肉汤 关东煮 车厘子 阔腿裤 加多宝 西瓜汁 油泼面
冰红茶 纪梵希 牛轧糖 内存卡 仲夏夜 马卡龙 羊蝎子 雪纳瑞 淘票票 修眉刀
双丰收 牛仔裙 成名曲 蔓越莓 美白针 美宝莲 曲奇饼 银耳汤 家居服 华夫饼
维尼熊 联发科 很久很久 祝你快乐 舍不得你 幸福美满 美妆博主 雅诗兰黛
祝你平安 田园生活 越来越近 祝你开心 喜大普奔 单身贵族 一天两天 保持沉默
心情舒畅 青春永驻 光鲜亮丽 孝顺父母 美丽大方 阳光普照 英俊潇洒 诗词歌赋
荣幸之至 梅雨季节 咸鱼翻身 何德何能 慎重考虑 远远不够 愿赌服输 元旦晚会
真真正正 花季少女 大驾光临 中秋佳节 汤汤水水 阴晴不定 无人驾驶 阿甘正传
思路清晰 五官端正 云卷云舒 孔雀开屏 英文单词 一分一秒 冉冉升起 玉米浓汤
谢谢啦 么么哒 亲爱的 小仙女 小哥哥 什么鬼 秀恩爱 单身狗 大长腿 正能量 棒棒哒 扎心了
美美哒 有对象 过分了 约起来 对不对 老司机 大实话 手机壳 太帅了 小清新 累死了 萌萌哒
异地恋 女汉子 少女心 高大上 重口味 小鲜肉 你懂得 剪短发 发际线 打酱油 再看看
有点冷 看情况 不科学 不然呢 很好玩 小公举 什么梗 好累啊 没兴趣 说清楚 记错了
太长了 心好累 下大雨 多运动 熊孩子 出太阳 键盘侠 段子手 再等等 搞事情 这玩意 有同感
去哪玩 没信号 完蛋了 有点远 不太懂 无压力 有能力 富二代 吹空调 洗完澡 很好用
超开心 很幸运 别提了 太麻烦 有内涵 这家店 没试过 别担心 接地气 广场舞
谢谢 饿了 谢啦 好嘞 得瑟 约起 雾霾 哇哦 直男 长痘 超美 吃土 暖心 秒回 抹茶
打脸 泡脚 戏精 热评 追剧 剁手 卫衣 洗白 超赞 学渣 装嫩 呆萌 炫富 魔都 秒赞
打码 水逆 撸串 约饭 互赞 带娃 尬聊 侧脸 摆拍 暖男 眼妆 泡芙 手抖 微单 泪点
约拍 手速 私发 紫薯 打榜 生蚝 省考 毕设 手帐 盗图 巴适 磨皮 催婚 泪目 同框 魔性
捂脸 遮瑕 吸猫 拿铁 二刷 手滑 穷游 日料 连跪 排片 番外 夜跑 显白 恐高 奶盖 酒驾
生煎 曲奇 晨跑 唇釉 嘟嘴 修眉 豆皮 干锅 脸盲 躺枪 内搭 街拍 耳夹
加油加油 好的好的 这么可爱 不存在的 不错不错 还好还好 王者荣耀 瑟瑟发抖 好吧好吧
越来越美 欢迎欢迎 洗洗睡吧 没来得及 想太多了 一个礼拜 躺在床上 在办公室 在图书馆
文艺青年 美食博主 什么专业 实在不行 小伙伴们 什么软件 还来得及 不得不说 休息休息
太过分了 只能这样 思考人生 这个想法 说的很对 考虑考虑 这么严重 不能理解 年轻真好
问题来了 没机会了 多谢多谢 笑而不语 那么厉害 还是单身 挺可爱的 太辛苦了 明天继续
现在想想 元气满满 没什么事 还没吃饭 出去吃饭 推荐一下 好好工作 什么活动 别想太多
感觉如何 很想知道 你说得对 哪个城市 放松一下 一觉醒来 那是当然 放飞自我 等了好久
好好生活 压力太大 天气不好
"""
# Locally authored terms for developer workflows and everyday transactions.
WORKFLOW = """
分支名 提交记录 撤销提交 合并请求 回退版本 冲突解决 代码审查 自动构建 脚本参数 持久化
冷启动 热启动 白屏 黑屏 秒开 首帧 帧率 掉帧 闪退 首屏 渲染器 加载中 自适应 深色模式 对比度
时间线 响应式 单元测试 回归测试 自动补全 代码片段 垃圾回收 堆内存 栈内存 内存泄漏 内存泄露
键值对 可选值 作用域 生命周期 扩展名 缓存池 连接池 局部变量 全局变量 枚举值 参数类型 实例化
内网 外网 端口号 网络配置 上下行 上行带宽 下行带宽 硬链接 软链接 索引表 分库分表 缺省值 兜底
弱引用 强引用 主线程 子线程 无阻塞 单线程 多线程 主队列 线程安全 并行处理 串行处理 异步执行
多任务 有状态 无状态 重试机制 退避策略 定时器 实时预览 预览版 调试版 测试版 正式版 编译期
首选项 菜单栏 键盘布局 显示器 分辨率 准确率 命中率 召回率 覆盖率 精确率 首字母 全拼 简拼 双拼
分词器 候选栏 候选框 上屏 选词 联想词 语义理解 上下文 文本框 替换词 自定义词 词条 词表 简体中文
成本价 价格表 直达车 到站时间 车辆信息 选座 早高峰 晚高峰 通勤时间 转乘 换乘站 取票口 检票口
出发地 目的地 到达时间 航站楼 候机楼 座位号 餐饮店 商场名 推荐菜 营业时间 开放时间 入场券
信用分 付款码 收款码 快递柜 免运费 到付 免邮 送餐时间 发票抬头 发票号码 付款记录 快递单号
"""
READINGS = {
    **domains.READINGS,
    '么么哒': 'mo mo da', '重巡洋舰': 'zhong xun yang jian', '重农抑商': 'zhong nong yi shang',
    '重装步兵': 'zhong zhuang bu bing', '重装上阵': 'zhong zhuang shang zhen',
    '安重根': 'an zhong gen', '重北轻南': 'zhong bei qing nan', '重光葵': 'zhong guang kui',
    '八重子': 'ba chong zi', '长公主': 'zhang gong zhu', '科乐美': 'ke le mei',
    '莎乐美': 'sha le mei', '灵魂乐': 'ling hun yue', '纽约爱乐': 'niu yue ai yue',
    '使徒行传': 'shi tu xing zhuan', '铭传大学': 'ming chuan da xue',
    '汉传佛教': 'han chuan fo jiao', '北传佛教': 'bei chuan fo jiao',
    '英雄传说': 'ying xiong chuan shuo', '宝生银行': 'bao sheng yin hang',
    '戴德梁行': 'dai de liang hang', '毕打行': 'bi da hang', '拱北行': 'gong bei hang',
    '公证行': 'gong zheng hang', '星光行': 'xing guang hang', '郑道传': 'zheng dao zhuan',
    '宫廷乐长': 'gong ting yue zhang', '了凡': 'liao fan', '藏传佛教': 'zang chuan fo jiao',
    '重口味': 'zhong kou wei', '重案': 'zhong an', '金贤重': 'jin xian zhong', '藏地': 'zang di',
    '都挺好': 'dou ting hao', '都变了': 'dou bian le', '还看今朝': 'hai kan jin zhao',
    '长相思': 'chang xiang si', '长相守': 'chang xiang shou', '长毛狗': 'chang mao gou',
    '本部长': 'ben bu zhang', '士官长': 'shi guan zhang', '西洋乐': 'xi yang yue',
    '楚乔传': 'chu qiao zhuan', '芈月传': 'mi yue zhuan', '悟空传': 'wu kong zhuan',
    '妖猫传': 'yao mao zhuan', '博人传': 'bo ren zhuan', '饿狼传': 'e lang zhuan',
    '丽姬传': 'li ji zhuan', '医馆笑传': 'yi guan xiao zhuan', '舞乐传奇': 'wu yue chuan qi',
    '白蛇传说': 'bai she chuan shuo', '有病得治': 'you bing dei zhi', '弹弹堂': 'dan dan tang',
    '朝鲜': 'chao xian', '朝代': 'chao dai', '朝廷': 'chao ting', '正月': 'zheng yue',
    '议付行': 'yi fu hang', '承兑行': 'cheng dui hang', '行纪': 'hang ji', '长毛猫': 'chang mao mao',
    '森参': 'sen shen', '参花茶': 'shen hua cha', '藏花素': 'zang hua su',
    '自调整': 'zi tiao zheng', '借新还旧': 'jie xin huan jiu', '长痘': 'zhang dou',
    '掉帧': 'diao zhen', '撤销提交': 'che xiao ti jiao', '重试': 'chong shi',
    '帧率': 'zhen lv', '命中率': 'ming zhong lv', '首帧': 'shou zhen', '怼': 'dui',
    '取关': 'qu guan', '干锅': 'gan guo', '一觉': 'yi jiao', '沐浴露': 'mu yu lu',
    '弹幕': 'dan mu', '卡顿': 'ka dun', '打码': 'da ma', '解耦': 'jie ou',
    '语义理解': 'yu yi li jie', '下行': 'xia xing', '下一站': 'xia yi zhan',
    '吊车': 'diao che', '牵绳': 'qian sheng', '星座': 'xing zuo', '蔓越莓': 'man yue mei',
    '和面': 'huo mian', '可用性': 'ke yong xing', '纤维': 'xian wei', '解锁': 'jie suo',
    '哪吒': 'ne zha', '朝阳区': 'chao yang qu', '重启': 'chong qi', '重塑': 'chong su',
    '重返': 'chong fan', '重排': 'chong pai', '重写': 'chong xie', '番茄': 'fan qie',
    '还贷': 'huan dai', '还款': 'huan kuan', '藏族': 'zang zu', '藏语': 'zang yu',
    '藏文': 'zang wen', '共享': 'gong xiang', '长大': 'zhang da', '长发': 'chang fa',
    '牛轧糖': 'niu ga tang', '行高': 'hang gao', '还本': 'huan ben', '重载': 'chong zai',
    '主调': 'zhu diao', '咽拭子': 'yan shi zi', '朝阳': 'chao yang', '省长': 'sheng zhang',
}
EXCLUDE = set('''
年在 后曾 后应 站前 区委常委 手按 上新 内都 果后 县医院 乔传 让我想死 杀千刀 傻妞
死小孩 事故调 取得后 施行后 夫夫 贱人 哪咤传奇 干隆 干隆帝 干隆年间 干坤 干县
大学校 匈帝国 民国总统 管理委员 人民委员 党干部
'''.split())
# For an ambiguous polyphone spanning a word boundary, reuse the normal
# dictionary reading of the rest of the word and repair only the final syllable.
CHIEFS = set('''
指令长 总会长 立法院长 法务部长 海关关长 陆军部长 伦敦市长 巴黎市长 柏林市长
巡查长 运输部长 会吏长 十夫长 通信部长 通讯部长
'''.split())
BIOGRAPHIES = set('''
穆天子传 尚书大传 双龙传 长恨歌传 春秋三传 风姿花传 韩诗外传 霍小玉传 机巧奇传
美勇传 虬髯客传 宋高僧传 唐才子传 续高僧传 贝多芬传 曹瞒传 崔致远传 斗神传 法显传
搜神传 武训传
'''.split())


def base_lexicon():
    known = {}
    for path in (ROOT / 'Data/pinyin.tsv', ROOT / 'Data/Language/conversation.tsv'):
        for row in path.read_text(encoding='utf-8').splitlines():
            if not row or row.startswith('#'):
                continue
            code, word, freq = row.split('\t')
            if int(freq) > known.get(word, (0, ''))[0]:
                known[word] = (int(freq), code)
    return {word: code for word, (_, code) in known.items()}


def spell(word, readings):
    if word in CHIEFS:
        return spell(word[:-1], readings) + ' zhang'
    if word in BIOGRAPHIES:
        return spell(word[:-1], readings) + ' zhuan'
    parts = []
    while word:
        for size in range(len(word), 0, -1):
            key = word[:size]
            if key in READINGS or key in readings:
                parts.append(READINGS.get(key) or readings[key])
                word = word[size:]
                break
        else:
            raise ValueError('unknown character in ' + word)
    return ' '.join(parts)


# CC0 labels (not descriptions) from the 2022-01-03 Wikidata extraction.
# These inputs, like THUOCL above, only provide spellings. A label is never
# a training sentence or a context-to-answer mapping.
WIKIDATA = 'https://huggingface.co/datasets/rayliuca/WikidataLabels/resolve/122b626f6127ca111659a4354590845b30736f9a'
LABELS = {
    'zh-cn': '2a4aa52f1cdf936125243542315697d93a666275a6ec5e744b99126473e9d958',
    'zh-hans': 'a9533975833208754480790b63565c6b89cbb4e8ff4a218131532f7416aac24e',
    'zh': 'dce9b1a651a55622cb3bf1531ade95b88927b9d63ad0395753320da8ba04de30',
}


def labels(directory, fetch):
    from pyarrow.parquet import ParquetFile

    table = {}
    conversions = local_path('build/v4/input/ts.txt')
    if sha256(conversions.read_bytes()).hexdigest() != '6b5a0a799bea2bb22c001f635eaa3fc2904310f0c08addbff275477a80ecf09a':
        raise ValueError('Unexpected character conversion table')
    for row in conversions.read_text(encoding='utf-8').splitlines():
        if row and not row.startswith('#'):
            c, values = row.split('\t')
            table[ord(c)] = values.split()[0]

    han = re.compile('[一-鿿]{2,4}')
    seen = set()
    for language, checksum in LABELS.items():
        path = directory / f'{language}.parquet'
        if fetch and not path.exists():
            from urllib.request import urlretrieve
            urlretrieve(f'{WIKIDATA}/{language}/label-00000-of-00001.parquet', path)
        if sha256(path.read_bytes()).hexdigest() != checksum:
            raise ValueError(f'Checksum mismatch for {path}')
        for batch in ParquetFile(path).iter_batches(batch_size=65536, columns=['label'], use_threads=False):
            for label in batch.column(0).to_pylist():
                # Character-only conversion cannot distinguish 乾隆 from 乾燥.
                if label and '乾' not in label and han.fullmatch(label):
                    term = label.translate(table)
                    if term not in seen:
                        seen.add(term)
                        yield term


def wiki_counts(directory):
    """Recount only the existing 100,000-article training stream."""
    source = local_path('build/v4/input/zh.txt')
    fingerprint = sha256()
    with source.open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            fingerprint.update(chunk)
    if fingerprint.hexdigest() != 'f1e667b167fca92370ffde7d3c2a03830b32413bba1ebcec20d7ad5cf718b7f0':
        raise ValueError('Run Tools/Language/articles.py to build the pinned article stream')
    if sys.byteorder != 'little':
        raise ValueError('The offline counter requires a little-endian machine')
    # The archived dictionaries may be on a read-only volume.
    with TemporaryDirectory() as temp:
        stage = Path(temp)
        subprocess.run(['clang++', '-O3', '-std=c++17', ROOT / 'Tools/Language/count.cpp',
                        '-o', stage / 'count'], check=True)
        with source.open('rb') as data, (stage / 'counts').open('wb') as output:
            subprocess.run([stage / 'count'], cwd=stage, stdin=data, stdout=output, check=True)
        return dict(struct.iter_unpack('<QI', (stage / 'counts').read_bytes()))


def entities(keys, counts, articles):
    total = sum(n for k, n in counts.items() if 0x4e00 <= k < 0xa000)
    terms = {}
    for key in keys:
        observed = counts.get(key, 0)
        if not observed:
            continue
        length = (key.bit_length() + 15) // 16
        # Skip noisy, two-character encyclopedia labels. Avoid promoting
        # obscure names on the highly ambiguous two-letter input path.
        if articles and (length == 2 or observed < 10):
            continue
        # Require positive pointwise mutual information at every possible cut.
        threshold = 10 if articles else (32 if length == 2 else 5)
        for shift in range(16, length * 16, 16):
            left, right = key >> shift, key & ((1 << shift) - 1)
            if observed * total < threshold * counts[left] * counts[right]:
                break
        else:
            terms[key] = observed

    # A dictionary label can also be a slice of a much more frequent name.
    # Discard it if a single adjacent Hanzi explains most occurrences.
    for longer, n in counts.items():
        if longer < 1 << 32:
            continue
        # 3- and 4-grams can extend 2- or 3-character labels.
        left = longer >> 16
        right = longer & (0xffffffffffff if longer > 0xffffffffffff else 0xffffffff)
        if left in terms and 4 * n >= 3 * terms[left]:
            del terms[left]
        if right in terms and 4 * n >= 3 * terms[right]:
            del terms[right]
    for key, n in terms.items():
        term = key.to_bytes(8, 'big').decode('utf-16-be').lstrip(chr(0))
        weight = min(40, 1 + n // 15) if articles else min(120, 2 + n // 6)
        yield term, weight


def quantities(counts):
    ordinals = '个 天 个月 秒 人 张 周 瓶 年 段 遍 辆 首 届 台 号 场 集 位 条 名 期 部'.split()
    units = '年 年前 年后 周 星期 个月 天 天内 天后 天前 号 日 点 点半 点钟 小时 分钟 秒 秒钟'.split()
    units += '场 次 期 遍 部 位 个 人 家 份 首 件 辆 台 条 间 种 座 张 公里 块钱 元 瓶 碗 杯 把'.split()
    digits = '一二三四五六七八九'
    numerals = list(digits + '十两几') + ['十' + c for c in digits] + ['二十' + c for c in digits]
    numerals.extend(['二十', '三十', '三十一'])
    for prefix, suffixes in [('', units), ('第', ordinals)]:
        for number in numerals:
            if prefix and number == '两':
                continue
            for suffix in suffixes:
                key = prefix + number + suffix
                if len(key) <= 4:
                    n = counts.get(int.from_bytes(key.encode('utf-16-be'), 'big'), 0)
                    if n >= 15:
                        yield key, min(160, 4 + n // 10)


def candidates(directory, fetch):
    sources = {field: digest for field, _, _, digest in domains.FIELDS}
    sources.update(EXTRA)
    for name, minimum in THRESHOLDS.items():
        file = f'THUOCL_{name}.txt'
        if fetch and not (directory / file).exists():
            data = download(f'{domains.THUOCL}/{file}', sources[name])
            (directory / file).write_bytes(data.encode('utf-8'))
        else:
            data = download(f'{domains.THUOCL}/{file}', sources[name], directory)
        for row in data.lstrip('\ufeff').splitlines():
            if not row.strip():
                continue
            term, number = (v.strip() for v in row.split('\t'))
            if not re.fullmatch('[一-鿿]{2,4}', term) or not number.isdigit():
                continue
            df = int(number)
            if df < minimum or (len(term) == 2 and df < 3 * minimum):
                continue
            if name == 'lishimingren' and len(term) == 2:
                continue
            yield term, min(160, 3 + 4 * (df // minimum).bit_length() ** 2)

    for term in WORKFLOW.split():
        yield term, 90 if len(term) == 2 else 160

    raw = FREQUENCIES.read_bytes()
    if sha256(raw).hexdigest() != '899f16e88d3f32d2396d4aa0f750f3e2b40d26374dfc6dd49b9768c1648ffbbb':
        raise ValueError('Run Tools/Language/corpus.py to build the pinned training counts')
    counts = dict(struct.iter_unpack('<QI', raw))
    del raw
    for term in CHAT.split():
        n = counts.get(int.from_bytes(term.encode('utf-16-be'), 'big'), 0)
        if n >= 32:
            yield term, min(1500, n // 6)
    yield from quantities(counts)
    keys = {int.from_bytes(term.encode('utf-16-be'), 'big') for term in labels(directory, fetch)
            if len(set(term)) > 1}
    yield from entities(keys, counts, articles=False)
    del counts
    yield from entities(keys, wiki_counts(directory), articles=True)


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('directory', nargs='?', type=Path)
    parser.add_argument('--offline', action='store_true', help='Require local inputs, never download')
    parser.add_argument('--fetch', action='store_true', help='Download missing dictionaries only')
    args = parser.parse_args()
    if args.fetch and (args.offline or os.environ.get('KEYBOARD_OFFLINE') == '1'):
        parser.error('--fetch cannot be used in offline mode')
    if args.directory is None:
        args.directory = ROOT / 'build/v5lex' if args.fetch else local_path('build/v5lex')
    if args.fetch:
        args.directory.mkdir(exist_ok=True, parents=True)
    readings = base_lexicon()
    weights = {}
    for term, weight in candidates(args.directory, args.fetch):
        if not 2 <= len(term) <= 4 or not all('一' <= c <= '鿿' for c in term):
            raise ValueError(f'Invalid label {term!r}')
        if any(fragment in term for fragment in ('自杀', '强奸', '卖淫', '干隆', '干清', '康干', '干嘉')):
            continue
        if term in readings or term in EXCLUDE or any(c not in readings for c in term):
            continue
        weights[term] = max(weight, weights.get(term, 0))
    codes = {term: spell(term, readings) for term in weights}
    syllables = {s for code in readings.values() for s in code.split()}
    lines = ['# Modified for keyboard from THUOCL, Wikidata and training counts. CC BY-SA 3.0. See THIRD_PARTY_NOTICES.md.\n']
    for term in sorted(weights, key=lambda t: (-weights[t], codes[t], t)):
        code = codes[term]
        if not syllables.issuperset(code.split()) or len(code.split()) != len(term):
            raise ValueError(f'Invalid reading {term} {code}')
        lines.append(f'{code}\t{term}\t{weights[term]}\n')
    data = ''.join(lines).encode('utf-8')
    temporary = TABLE.with_suffix('.tmp')
    temporary.write_bytes(data)
    temporary.replace(TABLE)
    print(f'{len(weights):,} extra readings, SHA-256 {sha256(data).hexdigest()}')


if __name__ == '__main__':
    main()

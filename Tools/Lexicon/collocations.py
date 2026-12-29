"""Curated everyday collocations, grouped by meaning and grammatical role.

Each group names a small set of interchangeable heads and compatible tails.
No combination crosses group boundaries. Use modest weights for the resulting
phrases so established readings retain priority.
"""

# Weight, heads, tails. Repeat a head across groups if only some objects fit.
GROUPS = [
    # Independent product names and the corresponding documents belong
    # in the index even if a longer verb + object form also exists.
    (460, "高铁 动车 火车 地铁 大巴 飞机 电影 演唱会 景区", "票"),
    (320, "高铁 动车 火车 地铁 大巴 飞机 电影 演唱会", "票价"),
    (480, "快递 物流 取件 签收 送货 发货 退货 提货 结算 付款 对账 送餐 购物 点餐 报销 申请 报价", "单"),
    (360, "快递 物流 取件 运 退款 交易", "单号"),
    (290, "电子 纸质 增值税", "发票"),
    (280, "快递 外卖 送餐 配送 销售 服务 工作 管理 技术 安全 调度", "员"),
    (300, "寄件 收件 联系 负责 付款 申请 经办 购买 收货 发货", "人"),
    # Stations, navigation, tickets and travel
    (450, "去 到 赶到 前往 到达", "机场 车站 地铁站 火车站 高铁站 汽车站 客运站 公交站 航站楼 酒店 市中心"),
    (220, "在 到了", "机场 车站 地铁站 火车站 高铁站 公交站 酒店 公司 楼下 路口"),
    (230, "机场 火车站 高铁站 地铁站 商场 酒店 公司 小区 学校", "附近 门口 旁边"),
    (180, "进站 出站 进城 出城 过江", "方向 通道"),
    (320, "地铁 火车 高铁 公交车", "晚点 到站"),
    (460, "坐 搭乘 乘坐 改坐", "公交车 公交 地铁 火车 高铁 动车 飞机 大巴 出租车"),
    (250, "打车 开车 骑车 步行 坐地铁 坐公交", "回家 上班 过去 过来"),
    (190, "公交车 地铁 大巴 火车 高铁", "时刻表"),
    (270, "买 订 退 预订 购买 预定 抢", "机票 车票 火车票 高铁票 门票 电影票 演唱会门票"),
    (170, "改签 退掉", "车票 机票 火车票 高铁票"),
    (200, "提前 网上 在线", "订票 买票 购票 退票 改签 值机"),
    (250, "航班 列车 高铁 车次", "信息 查询 变更"),
    (150, "出发 到达 起飞 降落 发车 检票 登机 乘车 取车 还车", "时间"),
    (260, "预订 预定 入住 换一家", "酒店 民宿 宾馆"),
    (320, "导航到 开车去 打车去", "机场 火车站 高铁站 地铁站 酒店 公司 学校 医院"),
    (230, "在路口 在楼下 在门口 在车站 在地铁站 在这儿 在这里", "等你 等我 上车 下车"),
    # Parcels, takeout and online shopping
    (480, "收 发 寄 取 拿 等 查 代收 帮我取 帮我拿 取一下 拿一下", "快递 包裹"),
    (260, "收取 寄出 收到 签收 领取 查询", "快递 包裹"),
    (240, "快递 包裹 外卖", "到了 到了没 到了吗 送到了 送到家 还没到 放门口 在楼下"),
    (240, "放在 放到 送到 送至", "门口 前台 楼下 快递柜 驿站 收发室"),
    (420, "叫 点 订 拿 取 等 送", "外卖"),
    (270, "点个 叫个 点份", "外卖"),
    (330, "配送 送达 到货 发货 收货 取件 送餐 上门", "时间"),
    (250, "输入 复制 提供 发送", "快递单号 物流单号 订单号 取件码 验证码"),
    (160, "订单 快递 物流 配送 退款 支付 发货 退货", "状态 信息 记录"),
    (280, "提交 确认 取消 查询 查看 修改 删除", "订单 预约 申请"),
    (270, "新增 添加 修改 删除 填写 确认", "收货地址 联系方式 手机号 联系人 地址"),
    (330, "申请 办理", "退款 退货 换货 退票 退订 售后"),
    (250, "下单 付款 支付 发货 退款 退货 充值 订阅 预约", "成功 失败"),
    (180, "立即 重新 在线", "下单 购买 支付 付款 充值 订购 预约"),
    (200, "联系 咨询 找一下", "客服 商家 卖家 快递员 骑手"),
    (210, "领取 使用 发放", "优惠券 代金券 礼品卡 红包"),
    # Office and communication
    (390, "发 发送 收到 回复 转发 查看 查收", "邮件 消息 通知 邀请 短信"),
    (280, "发一条 收到一条 回复一条", "消息 短信 通知"),
    (210, "发一封 收到一封 回复一封 写一封 转发一封", "邮件 电子邮件"),
    (300, "把 发送 转发 分享 打开 复制", "会议链接 文档链接 邀请链接 下载链接"),
    (260, "上传 下载 打开 保存 删除 发送 备份 共享", "文件 图片 附件 文档 表格 视频 照片 压缩包"),
    (300, "把这份 把我的", "文件 文档 表格 报告 材料 简历"),
    (200, "整理 更新 修改 编辑 查看", "文档 表格 报告 会议记录 会议纪要 工作计划 项目计划 个人资料"),
    (250, "确认 确定 调整 安排 更改", "时间 地点 会议时间 开会时间 面试时间 日程 行程"),
    (240, "参加 召开 安排 组织 取消", "会议 视频会议 例会 周会 讨论会 线上会议"),
    (240, "安排一个 参加一个 发起一个", "会议 视频会议 电话会议"),
    (230, "同步一下 汇报一下 更新一下 确认一下 跟进一下", "进度 情况 项目进度 工作进展"),
    (220, "联系 通知 提醒 告诉 问一下", "同事 客户 负责人 大家 对方"),
    (210, "提交 查看 处理 审核", "申请 报告 反馈 工单 需求 报销单 请假申请"),
    (210, "把 请看 请查看 请确认", "附件 邮件 文档 链接 会议纪要"),
    # Useful times and days, without generating complete sentences.
    (490, "今天 明天 后天 昨天 前天", "早上 上午 中午 下午 晚上 凌晨"),
    (230, "这周 本周 下周 周末 这个周末 下个周末", "有空 有时间 加班 出差 开会 安排"),
    (320, "今天 明天 后天 今晚 明晚 周末", "几点 几点钟 有空 有时间 下班 放假 上班 见面 开会 吃饭"),
    (280, "明天 早上 上午 下午 晚上", "再说 再看 再聊 见面"),
    (270, "提前 推迟 延后 还有", "五分钟 十分钟 十五分钟 二十分钟 半小时 一个小时 一小时 两小时 一天 两天"),
    (160, "五分钟 十分钟 十五分钟 二十分钟 半小时 一个小时 两小时 三小时 一天 两天 三天 一周 两周 一个月", "前 后 以后 之内"),
    (260, "上个月 这个月 下个月 本月 今年 明年 去年", "开始 结束 放假 出差"),
    # Meals and beverages
    (320, "吃 想吃 一起吃 去吃", "早饭 午饭 晚饭 早餐 午餐 晚餐 夜宵 火锅 烤肉 烧烤 面条 饺子 拉面 米饭"),
    (300, "点一份 来一份 加一份 要一份", "米饭 炒饭 炒面 薯条 饺子 沙拉 牛排 套餐 甜点"),
    (280, "来一碗 要一碗 吃一碗", "米饭 粥 面 牛肉面 拉面 汤 馄饨"),
    (300, "点一杯 来一杯 要一杯 喝一杯 买一杯 喝杯 买杯", "咖啡 奶茶 美式 拿铁 冰美式 热拿铁 柠檬茶 果汁 可乐"),
    (270, "喝点 喝一口 喝杯 来杯", "水 温水 热水 茶 咖啡 牛奶"),
    (160, "一杯 两杯 大杯 中杯 小杯", "美式 拿铁 冰美式 咖啡 奶茶 果茶"),
    (230, "少冰 去冰 正常冰", "三分糖 五分糖 七分糖 半糖 少糖 无糖"),
    (180, "少放 多放 不加", "香菜 葱 辣椒 葱花 冰 糖 盐"),
    # Physical controls and settings
    (420, "打开 关掉 关闭 开一下 关一下", "灯 空调 电视 风扇 电源 电脑 热水器"),
    (270, "把门 把窗户 把窗帘", "打开 关上"),
    (270, "打开 关闭 开启 关掉", "蓝牙 无线网络 热点 定位 通知 提醒 麦克风 摄像头 飞行模式 低电量模式 勿扰模式 深色模式 自动更新 屏幕共享"),
    (220, "连接 断开 重新连接", "网络 蓝牙 无线网络 热点 耳机 显示器"),
    (240, "调整 调高 调低 设置", "亮度 音量 屏幕亮度 铃声音量"),
    (250, "切换 更换 选择", "中文输入法 英文输入法 输入法 输入源 键盘布局"),
]

# Only combine a city with its own airport/rail hubs. Both the short
# destination and its full name are useful for mixed spellings.
for city, hubs, facility in (
    ("上海", "虹桥 浦东", "机场"), ("北京", "首都 大兴", "机场"),
    ("广州", "白云", "机场"), ("深圳", "宝安", "机场"),
    ("成都", "天府 双流", "机场"), ("杭州", "萧山", "机场"),
    ("南京", "禄口", "机场"), ("重庆", "江北", "机场"),
    ("武汉", "天河", "机场"), ("西安", "咸阳", "机场"),
    ("厦门", "高崎", "机场"), ("昆明", "长水", "机场"),
    ("长沙", "黄花", "机场"), ("青岛", "胶东", "机场"),
    ("上海", "虹桥", "站"), ("武汉", "汉口 武昌", "站"),
    ("北京", "朝阳 丰台", "站"), ("苏州", "园区", "站"),
):
    for hub in hubs.split():
        GROUPS.append((530, city, hub + " " + hub + facility))
        GROUPS.append((380, hub, facility))

for week in ("周", "星期", "下周", "上周", "这周", "本周"):
    days = " ".join(week + day for day in "一二三四五六日")
    GROUPS.append((230, days, "早上 上午 中午 下午 晚上"))


def merge(entries: dict[tuple[str, str], int]) -> None:
    # Only characters already present in the base dictionary are allowed.
    # The most frequent single-character reading generally works. Spell out
    # readings that depend on the usage in these groups.
    readings = {}
    for (code, word), weight in entries.items():
        if len(word) == 1 and weight > readings.get(word, (0, ""))[0]:
            readings[word] = (weight, code)

    special = {"咖": "ka", "地": "di", "重": "chong", "调": "tiao", "差": "chai", "厦": "xia", "朝": "chao", "单": "dan"}

    def spelling(part: str) -> str:
        if part.startswith("重庆"):
            return "chong qing"
        if part.startswith("长") and part in {"长水", "长水机场", "长沙"}:
            return "chang " + " ".join(readings[c][1] for c in part[1:])
        if part == "还车":
            return "huan che"
        return " ".join(special.get(c, readings[c][1]) for c in part)

    for weight, heads, tails in GROUPS:
        for head in heads.split():
            first = spelling(head)
            for tail in tails.split():
                key = (f"{first} {spelling(tail)}", head + tail)
                entries[key] = max(weight, entries.get(key, 0))

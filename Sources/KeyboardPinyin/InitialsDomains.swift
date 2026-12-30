import Foundation

/// Product vocabulary and technical collocations are underrepresented in
/// spoken conversation. A cue can only boost an existing phonetic match.
enum InitialsDomains {
    private static let lexicon: [UInt64: [UInt64]] = {
        var table = [UInt64: [UInt64]]()
        func link(_ triggers: String, _ terms: String) {
            let targets = terms.split(separator: " ").map { AssociationModel.history(String($0)) }
            for token in triggers.split(separator: " ") {
                table[AssociationModel.history(String(token)), default: []].append(contentsOf: targets)
            }
        }
        link("添加 互加 加个 加下 加一下 好友 联系方式", "微信 好友 账号 电话 联系人 群聊 备注")
        link("发到 发给 转到 转发到 发送到 分享到 上传到", "微信 邮箱 群里 网盘 服务器 朋友圈 群聊 手机 电脑")
        link("连接 插拔 拔掉 插上 插入 拔出 接上", "网线 电源 充电器 接口 数据线 显示器 耳机")
        link("连接 配对 开启 打开 关闭 关掉", "蓝牙 热点 网络 无线网络 定位 设置 相机")
        link("桌面 屏幕 窗口 锁屏 系统", "背景 壁纸 分辨率 图标 设置 字体 主题")
        link("网站 域名 服务器", "备案 地址 注册 证书 配置 服务 安全")
        link("代码 工程 项目 仓库", "编译 构建 测试 合并 部署 依赖 版本 分支")
        link("构建 编译 部署 发布", "失败 成功 脚本 命令 项目 版本 环境")
        link("提交 推送 合并 拉取 回滚 更新", "代码 分支 版本 请求 记录 改动")
        link("重启 启动 打开 关闭", "应用 电脑 系统 程序 服务 终端 浏览器 服务器")
        link("删除 新建 编辑 保存 上传 下载", "文件 文档 图片 目录 文件夹 附件")
        link("运行 执行 调试", "程序 代码 脚本 命令 测试 应用")
        link("调用 定义 声明 返回 传入", "接口 函数 方法 参数 变量 类型 数组 对象")
        link("登录 注册 登陆 注销 验证", "账号 密码 手机号 验证码 用户 邮箱 账户")
        link("切换 安装 卸载 更新", "输入法 系统 应用 软件 版本 语言")
        return table
    }()

    static func boost(_ cues: inout [UInt64: Double], history: UInt64, predicate: UInt64) {
        func apply(_ key: UInt64, bonus: Double) {
            for shift in [0, 16, 32] {
                let suffix = key & (UInt64.max >> shift)
                if let terms = lexicon[suffix] {
                    for term in terms { cues[term] = max(cues[term] ?? 0, bonus) }
                    break
                }
            }
        }
        apply(history, bonus: 7.5)
        if predicate != 0 { apply(predicate, bonus: 6.5) }
    }
}

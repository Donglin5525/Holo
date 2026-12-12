//
//  UnifiedIconCatalog.swift
//  Holo
//
//  用户自建实体（习惯/财务项目/记账分类）统一单色线性图标精选目录
//  12 分组 · 184 唯一线性矢量资产（同源 256×256 16px 描边风格：Phosphor Regular + 自绘科目图标）
//  定稿与拍板记录见 docs/_common/notes/2026-10-21-用户自建实体图标体系统一-盘点与映射表.md
//  可加载性由 HoloTests（HabitIconPresetsTests.swift）断言兜底
//

import Foundation

nonisolated enum UnifiedIconCatalog {

    // MARK: - 模型

    struct Item: Identifiable {
        /// Asset Catalog 资产名（全目录统一线性矢量）
        let name: String
        /// 中文标签
        let label: String
        /// 是否为 Asset Catalog 自绘资产
        let isAsset: Bool

        var id: String { name }

        init(name: String, label: String, isAsset: Bool = true) {
            self.name = name
            self.label = label
            self.isAsset = isAsset
        }
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        /// 分组标题小图标（无实心 SF Symbol，仅展示不占精选名额）
        let icon: String
        let items: [Item]
    }

    // MARK: - 目录

    static let sections: [Section] = [
        Section(id: "sport", title: String(localized: "运动健身"), icon: "figure.run", items: [
            Item(name: "entity_walk", label: String(localized: "散步")),
            Item(name: "finance_gym", label: String(localized: "跑步")),
            Item(name: "entity_barbell", label: String(localized: "健身")),
            Item(name: "entity_yoga", label: String(localized: "瑜伽")),
            Item(name: "entity_swim", label: String(localized: "游泳")),
            Item(name: "finance_bicycle", label: String(localized: "骑行")),
            Item(name: "entity_sneaker_move", label: String(localized: "跳绳")),
            Item(name: "entity_footprints", label: String(localized: "步数")),
            Item(name: "entity_flexibility", label: String(localized: "拉伸")),
            Item(name: "entity_court", label: String(localized: "球类")),
            Item(name: "finance_bonus", label: String(localized: "夺冠")),
            Item(name: "entity_lotus", label: String(localized: "身心")),
            Item(name: "entity_heart", label: String(localized: "心率")),
            Item(name: "finance_camping", label: String(localized: "露营")),
            Item(name: "finance_ski", label: String(localized: "滑雪")),
            Item(name: "finance_badminton", label: String(localized: "羽毛球")),
            Item(name: "finance_surf", label: String(localized: "海岛")),
            Item(name: "finance_tennis", label: String(localized: "网球")),
            Item(name: "finance_basketball", label: String(localized: "篮球")),
            Item(name: "finance_swimming", label: String(localized: "泳池")),
            Item(name: "finance_cycling", label: String(localized: "公路车")),
            Item(name: "finance_yoga", label: String(localized: "普拉提")),
        ]),
        Section(id: "health", title: String(localized: "健康身体"), icon: "stethoscope", items: [
            Item(name: "finance_water", label: String(localized: "喝水")),
            Item(name: "entity_bed", label: String(localized: "睡眠")),
            Item(name: "entity_moon", label: String(localized: "早睡")),
            Item(name: "entity_sun", label: String(localized: "早起")),
            Item(name: "entity_brain", label: String(localized: "冥想")),
            Item(name: "finance_medicine", label: String(localized: "服药")),
            Item(name: "cat_medical", label: String(localized: "医疗")),
            Item(name: "entity_scales", label: String(localized: "体重")),
            Item(name: "entity_eye", label: String(localized: "护眼")),
            Item(name: "entity_bandaids", label: String(localized: "护理")),
            Item(name: "entity_hand_palm", label: String(localized: "护肤")),
            Item(name: "entity_person_stand", label: String(localized: "站立")),
            Item(name: "finance_skincare", label: String(localized: "精华护肤")),
            Item(name: "finance_cosmetics", label: String(localized: "美妆")),
            Item(name: "finance_dental", label: String(localized: "牙科")),
            Item(name: "finance_glasses", label: String(localized: "眼镜")),
            Item(name: "finance_massage", label: String(localized: "温泉SPA")),
        ]),
        Section(id: "learning", title: String(localized: "学习成长"), icon: "book", items: [
            Item(name: "finance_books", label: String(localized: "阅读")),
            Item(name: "entity_book", label: String(localized: "书本")),
            Item(name: "entity_translate", label: String(localized: "外语")),
            Item(name: "entity_pencil", label: String(localized: "写作")),
            Item(name: "entity_file_text", label: String(localized: "文档")),
            Item(name: "finance_course", label: String(localized: "课程")),
            Item(name: "entity_lightbulb", label: String(localized: "灵感")),
            Item(name: "entity_puzzle", label: String(localized: "技能")),
            Item(name: "entity_code", label: String(localized: "编程")),
            Item(name: "entity_highlighter", label: String(localized: "划重点")),
            Item(name: "entity_check_square", label: String(localized: "打卡")),
            Item(name: "finance_keyboard", label: String(localized: "外设")),
            Item(name: "finance_laptop", label: String(localized: "电脑")),
            Item(name: "finance_ai_sub", label: String(localized: "AI订阅")),
            Item(name: "finance_subscription", label: String(localized: "会员订阅")),
        ]),
        Section(id: "food", title: String(localized: "饮食"), icon: "fork.knife", items: [
            Item(name: "entity_fork_knife", label: String(localized: "正餐")),
            Item(name: "finance_breakfast", label: String(localized: "早餐")),
            Item(name: "finance_fruit", label: String(localized: "水果")),
            Item(name: "finance_hotpot", label: String(localized: "火锅")),
            Item(name: "finance_dessert", label: String(localized: "甜点")),
            Item(name: "finance_coffee", label: String(localized: "咖啡")),
            Item(name: "finance_tea", label: String(localized: "茶")),
            Item(name: "finance_milktea", label: String(localized: "奶茶")),
            Item(name: "finance_ramen", label: String(localized: "拉面")),
            Item(name: "finance_bakery", label: String(localized: "烘焙")),
            Item(name: "finance_pourover", label: String(localized: "手冲")),
            Item(name: "finance_icecream", label: String(localized: "冰淇淋")),
            Item(name: "finance_cocktail", label: String(localized: "微醺")),
            Item(name: "finance_bbq", label: String(localized: "烧烤")),
            Item(name: "finance_snack", label: String(localized: "零食")),
            Item(name: "finance_beer", label: String(localized: "啤酒")),
            Item(name: "finance_sushi", label: String(localized: "寿司")),
            Item(name: "finance_pizza", label: String(localized: "披萨")),
            Item(name: "finance_cloche", label: String(localized: "大餐")),
            Item(name: "finance_teapot", label: String(localized: "功夫茶")),
            Item(name: "entity_hot_cup", label: String(localized: "咖啡杯")),
            Item(name: "finance_alcohol", label: String(localized: "酒")),
            Item(name: "finance_takeout", label: String(localized: "外带")),
            Item(name: "entity_cake", label: String(localized: "蛋糕")),
        ]),
        Section(id: "transport", title: String(localized: "出行交通"), icon: "car", items: [
            Item(name: "cat_transport", label: String(localized: "汽车")),
            Item(name: "entity_car_profile", label: String(localized: "出行")),
            Item(name: "finance_bus", label: String(localized: "公交")),
            Item(name: "finance_subway", label: String(localized: "地铁火车")),
            Item(name: "entity_tram", label: String(localized: "有轨电车")),
            Item(name: "finance_flight", label: String(localized: "飞机")),
            Item(name: "entity_flight_takeoff", label: String(localized: "航班")),
            Item(name: "entity_sailboat", label: String(localized: "船艇")),
            Item(name: "entity_scooter", label: String(localized: "小型电动车")),
            Item(name: "finance_fuel", label: String(localized: "加油")),
            Item(name: "finance_parking", label: String(localized: "停车")),
            Item(name: "finance_ev_charge", label: String(localized: "充电")),
            Item(name: "finance_luggage", label: String(localized: "差旅")),
            Item(name: "finance_hotel", label: String(localized: "住宿")),
            Item(name: "finance_passport", label: String(localized: "签证")),
            Item(name: "finance_highspeed", label: String(localized: "高铁")),
        ]),
        Section(id: "home", title: String(localized: "家居生活"), icon: "house", items: [
            Item(name: "cat_housing", label: String(localized: "住所")),
            Item(name: "finance_rent", label: String(localized: "房租")),
            Item(name: "finance_property", label: String(localized: "物业")),
            Item(name: "finance_electricity", label: String(localized: "电费")),
            Item(name: "finance_gas", label: String(localized: "燃气")),
            Item(name: "finance_internet", label: String(localized: "网络")),
            Item(name: "finance_repair", label: String(localized: "维修")),
            Item(name: "entity_trash", label: String(localized: "清洁")),
            Item(name: "entity_shower", label: String(localized: "洗浴")),
            Item(name: "entity_paint_roller", label: String(localized: "翻新")),
            Item(name: "finance_phone", label: String(localized: "通讯")),
            Item(name: "finance_daily", label: String(localized: "采购")),
            Item(name: "finance_perfume", label: String(localized: "香水")),
            Item(name: "finance_candle", label: String(localized: "香薰")),
            Item(name: "finance_clothes", label: String(localized: "服饰")),
            Item(name: "finance_shoes", label: String(localized: "鞋包")),
            Item(name: "finance_jewelry", label: String(localized: "珠宝")),
            Item(name: "finance_furniture", label: String(localized: "家具")),
            Item(name: "finance_appliance", label: String(localized: "家电")),
            Item(name: "finance_sofa", label: String(localized: "软装")),
            Item(name: "finance_lamp", label: String(localized: "灯具")),
            Item(name: "finance_watch", label: String(localized: "腕表")),
        ]),
        Section(id: "finance", title: String(localized: "金钱事务"), icon: "yensign.circle", items: [
            Item(name: "entity_cny", label: String(localized: "人民币")),
            Item(name: "entity_money", label: String(localized: "现金")),
            Item(name: "entity_dollar_circle", label: String(localized: "储蓄")),
            Item(name: "cat_inc_invest", label: String(localized: "投资")),
            Item(name: "entity_chart_pie", label: String(localized: "配置")),
            Item(name: "finance_repayment", label: String(localized: "信用卡")),
            Item(name: "entity_percent", label: String(localized: "利息")),
            Item(name: "entity_briefcase", label: String(localized: "工资")),
            Item(name: "entity_bank", label: String(localized: "银行")),
            Item(name: "finance_tax", label: String(localized: "发票")),
            Item(name: "entity_package", label: String(localized: "快递")),
            Item(name: "finance_gold", label: String(localized: "黄金")),
            Item(name: "finance_house_key", label: String(localized: "置业")),
            Item(name: "finance_piggy", label: String(localized: "存钱")),
            Item(name: "finance_receipt_tax", label: String(localized: "税务账单")),
        ]),
        Section(id: "entertainment", title: String(localized: "娱乐创造"), icon: "party.popper", items: [
            Item(name: "entity_music_notes", label: String(localized: "音乐")),
            Item(name: "finance_movie", label: String(localized: "电影")),
            Item(name: "finance_game", label: String(localized: "游戏")),
            Item(name: "entity_guitar", label: String(localized: "乐器")),
            Item(name: "finance_ktv", label: String(localized: "唱歌")),
            Item(name: "entity_camera", label: String(localized: "摄影")),
            Item(name: "finance_art", label: String(localized: "绘画")),
            Item(name: "entity_dice", label: String(localized: "桌游")),
            Item(name: "entity_confetti", label: String(localized: "庆祝")),
            Item(name: "finance_ticket", label: String(localized: "展演")),
            Item(name: "finance_exhibition", label: String(localized: "展览")),
            Item(name: "finance_headphones", label: String(localized: "耳机")),
            Item(name: "finance_camera", label: String(localized: "摄影器材")),
            Item(name: "finance_vinyl", label: String(localized: "黑胶")),
            Item(name: "finance_blindbox", label: String(localized: "盲盒")),
            Item(name: "finance_concert", label: String(localized: "演唱会")),
            Item(name: "finance_theater", label: String(localized: "话剧")),
            Item(name: "finance_boardgame", label: String(localized: "桌游棋牌")),
            Item(name: "finance_museum", label: String(localized: "博物馆")),
        ]),
        Section(id: "social", title: String(localized: "人际情感"), icon: "person.2", items: [
            Item(name: "entity_users", label: String(localized: "社交")),
            Item(name: "entity_users_three", label: String(localized: "亲子")),
            Item(name: "entity_user_check", label: String(localized: "人脉")),
            Item(name: "cat_entertain", label: String(localized: "心情")),
            Item(name: "entity_clapping", label: String(localized: "鼓掌")),
            Item(name: "finance_gift", label: String(localized: "礼物")),
            Item(name: "finance_donation", label: String(localized: "感恩")),
            Item(name: "entity_chats", label: String(localized: "聊天")),
            Item(name: "entity_star", label: String(localized: "喜爱")),
            Item(name: "finance_baby", label: String(localized: "母婴")),
            Item(name: "finance_ring", label: String(localized: "婚恋")),
        ]),
        Section(id: "nature", title: String(localized: "自然植物"), icon: "leaf", items: [
            Item(name: "entity_leaf", label: String(localized: "绿植")),
            Item(name: "entity_tree", label: String(localized: "树木")),
            Item(name: "entity_sparkle", label: String(localized: "闪光")),
            Item(name: "entity_paw", label: String(localized: "宠物")),
            Item(name: "finance_cat", label: String(localized: "猫咪")),
            Item(name: "finance_dog", label: String(localized: "狗狗")),
            Item(name: "finance_pet_supply", label: String(localized: "宠粮")),
            Item(name: "finance_flowers", label: String(localized: "鲜花")),
            Item(name: "entity_sun_horizon", label: String(localized: "日出")),
            Item(name: "finance_cloud", label: String(localized: "天气")),
        ]),
        Section(id: "restraint", title: String(localized: "自律戒除"), icon: "xmark.shield", items: [
            Item(name: "habit_nosmoking", label: String(localized: "戒烟")),
            Item(name: "entity_shield_slash", label: String(localized: "戒除")),
            Item(name: "entity_mobile_slash", label: String(localized: "少玩手机")),
            Item(name: "entity_moon_stars", label: String(localized: "少熬夜")),
            Item(name: "entity_bell_slash", label: String(localized: "少刷视频")),
            Item(name: "entity_minus_circle", label: String(localized: "减少")),
            Item(name: "entity_timer", label: String(localized: "控制")),
        ]),
        Section(id: "general", title: String(localized: "通用"), icon: "checkmark.circle", items: [
            Item(name: "entity_check_circle", label: String(localized: "打卡")),
            Item(name: "entity_target", label: String(localized: "目标")),
            Item(name: "entity_tag", label: String(localized: "标签")),
            Item(name: "entity_flag", label: String(localized: "里程碑")),
            Item(name: "entity_bookmark", label: String(localized: "收藏")),
            Item(name: "entity_clock", label: String(localized: "时间")),
        ]),
    ]

    // MARK: - 派生

    /// 扁平化全部图标名（保持分组顺序）
    static let allNames: [String] = sections.flatMap { $0.items.map(\.name) }

    static func contains(_ name: String) -> Bool {
        allNames.contains(name)
    }

    /// 图标名是否为 Asset Catalog 自绘资产（供渲染层走 template 染色分支）。
    /// 按前缀识别而非精选集成员判断：存量数据里的历史资产（如分类的 finance_movie）
    /// 不在精选集内时，仍需按资产正常渲染，展示不受精选集收敛影响。
    /// 真源在 EntityIconAsset（HabitType.swift，Widget 扩展同样可见）。
    static func isAssetIcon(_ name: String) -> Bool {
        EntityIconAsset.isAsset(name)
    }

    /// 存量 SF Symbol 实体图标（习惯/财务项目/记账分类/AI 卡片）到同源线性矢量资产的 1:1 映射桥。
    /// 不改写老用户 CoreData/CloudKit 落库值，展示层与选择器高亮直接无感收口为统一线性风。
    static let sfSymbolToLinearAsset: [String: String] = [
        // ━━━ 运动健身 ━━━
        "figure.walk": "entity_walk",
        "figure.walk.arrival": "entity_walk",
        "figure.run": "finance_gym",
        "dumbbell.fill": "entity_barbell",
        "figure.yoga": "entity_yoga",
        "figure.pool.swim": "entity_swim",
        "bicycle": "finance_bicycle",
        "figure.jumprope": "entity_sneaker_move",
        "figure.step.training": "entity_footprints",
        "figure.flexibility": "entity_flexibility",
        "sportscourt.fill": "entity_court",
        "trophy.fill": "finance_bonus",
        "figure.mind.and.body": "entity_lotus",
        "heart.fill": "entity_heart",
        "heart": "entity_heart",

        // ━━━ 健康身体 ━━━
        "drop.fill": "finance_water",
        "drop": "finance_water",
        "bed.double.fill": "entity_bed",
        "moon.fill": "entity_moon",
        "moonphase.waning.crescent": "entity_moon",
        "sun.max.fill": "entity_sun",
        "sun.max": "entity_sun",
        "brain.head.profile": "entity_brain",
        "pill.fill": "finance_medicine",
        "cross.case.fill": "cat_medical",
        "scalemass.fill": "entity_scales",
        "eye.fill": "entity_eye",
        "bandage.fill": "entity_bandaids",
        "hand.raised.fill": "entity_hand_palm",
        "figure.stand": "entity_person_stand",
        "stethoscope": "entity_stethoscope",
        "heart.circle.fill": "finance_dental",

        // ━━━ 学习成长 ━━━
        "book.fill": "finance_books",
        "book": "finance_books",
        "book.closed.fill": "entity_book",
        "text.book.closed.fill": "finance_textbook",
        "character.book.closed.fill": "entity_translate",
        "pencil": "entity_pencil",
        "pencil.line": "finance_stationery",
        "doc.text.fill": "entity_file_text",
        "graduationcap.fill": "finance_course",
        "lightbulb.fill": "entity_lightbulb",
        "puzzlepiece.fill": "entity_puzzle",
        "chevron.left.forwardslash.chevron.right": "entity_code",
        "highlighter": "entity_highlighter",
        "checkmark.rectangle.fill": "entity_check_square",
        "laptopcomputer": "finance_laptop",
        "arrow.trianglehead.clockwise": "finance_subscription",

        // ━━━ 饮食 ━━━
        "fork.knife": "entity_fork_knife",
        "cup.and.saucer.fill": "entity_hot_cup",
        "cup.and.saucer": "entity_hot_cup",
        "wineglass.fill": "finance_alcohol",
        "wineglass": "finance_alcohol",
        "takeoutbag.and.cup.and.straw.fill": "finance_takeout",
        "birthday.cake.fill": "entity_cake",
        "popcorn.fill": "entity_popcorn",
        "carrot.fill": "entity_carrot",
        "sunrise.fill": "entity_sun_horizon",
        "cart.fill": "entity_cart",
        "bag.fill": "cat_shopping",

        // ━━━ 出行交通 ━━━
        "car.fill": "cat_transport",
        "car.side.fill": "entity_car_profile",
        "bus.fill": "finance_bus",
        "train.side.front.car": "finance_subway",
        "train.side.rear.car": "finance_train",
        "tram.fill": "entity_tram",
        "airplane": "finance_flight",
        "airplane.departure": "entity_flight_takeoff",
        "sailboat.fill": "entity_sailboat",
        "scooter": "entity_scooter",
        "fuelpump.fill": "finance_fuel",
        "parkingsign.circle.fill": "finance_parking",
        "bolt.car.fill": "finance_ev_charge",
        "car.rear.waves.up.fill": "finance_carwash",
        "wrench.and.screwdriver.fill": "finance_carmaint",

        // ━━━ 家居生活 ━━━
        "house.fill": "cat_housing",
        "key.fill": "finance_rent",
        "building.2.fill": "finance_property",
        "bolt.fill": "finance_electricity",
        "flame.fill": "finance_gas",
        "wifi": "finance_internet",
        "wrench.fill": "finance_repair",
        "trash.fill": "entity_trash",
        "shower.fill": "entity_shower",
        "paintbrush.fill": "entity_paint_roller",
        "phone.fill": "finance_phone",
        "basket.fill": "finance_daily",
        "hanger": "entity_hanger",
        "desktopcomputer": "entity_desktop",
        "sofa.fill": "entity_sofa",
        "tv.fill": "finance_appliance",
        "scissors": "entity_scissors",
        "washer.fill": "finance_laundry",
        "person.2.badge.gearshape.fill": "finance_cleaning",
        "shippingbox.and.arrow.backward.fill": "finance_moving",

        // ━━━ 金钱事务 ━━━
        "yensign.circle.fill": "entity_cny",
        "banknote.fill": "entity_money",
        "dollarsign.circle.fill": "entity_dollar_circle",
        "chart.line.uptrend.xyaxis": "cat_inc_invest",
        "chart.pie.fill": "entity_chart_pie",
        "creditcard.fill": "finance_repayment",
        "percent": "entity_percent",
        "briefcase.fill": "entity_briefcase",
        "building.columns.fill": "entity_bank",
        "building.columns.circle.fill": "finance_tax",
        "receipt": "finance_tax",
        "shippingbox.fill": "entity_package",
        "dollarsign.arrow.circlepath": "finance_fee",
        "giftcard.fill": "income_subsidy",

        // ━━━ 娱乐创造 ━━━
        "music.note.list": "entity_music_notes",
        "film.fill": "finance_movie",
        "gamecontroller.fill": "finance_game",
        "guitars.fill": "entity_guitar",
        "mic.fill": "finance_ktv",
        "camera.fill": "entity_camera",
        "paintpalette": "finance_art",
        "dice.fill": "entity_dice",
        "party.popper": "entity_confetti",
        "ticket.fill": "finance_ticket",
        "photo.artframe": "finance_exhibition",
        "play.tv.fill": "finance_video",

        // ━━━ 人际情感 ━━━
        "person.2.fill": "entity_users",
        "figure.and.child.holdinghands": "entity_users_three",
        "person.crop.circle.badge.checkmark": "entity_user_check",
        "face.smiling.fill": "cat_entertain",
        "hands.clap.fill": "entity_clapping",
        "gift.fill": "finance_gift",
        "heart.text.square.fill": "finance_donation",
        "bubble.left.and.bubble.right.fill": "entity_chats",
        "star.fill": "entity_star",

        // ━━━ 自然植物 ━━━
        "leaf.fill": "entity_leaf",
        "tree.fill": "entity_tree",
        "sparkles": "entity_sparkle",
        "pawprint.fill": "entity_paw",
        "sun.horizon.fill": "entity_sun_horizon",
        "cloud.fill": "finance_cloud",

        // ━━━ 自律戒除 ━━━
        "xmark.shield.fill": "entity_shield_slash",
        "iphone.slash": "entity_mobile_slash",
        "moon.zzz.fill": "entity_moon_stars",
        "moon.stars": "entity_moon_stars",
        "moon.stars.fill": "entity_moon_stars",
        "bell.slash.fill": "entity_bell_slash",
        "minus.circle.fill": "entity_minus_circle",
        "timer": "entity_timer",
        "smoke.fill": "entity_cigarette",
        "shield.checkered": "finance_insurance",

        // ━━━ 通用与历史兜底 ━━━
        "checkmark.circle": "entity_check_circle",
        "target": "entity_target",
        "tag.fill": "entity_tag",
        "flag.fill": "entity_flag",
        "bookmark.fill": "entity_bookmark",
        "clock.fill": "entity_clock",
        "ellipsis.circle.fill": "finance_other_exp",
        "questionmark.folder.fill": "cat_other_exp",
        "questionmark.circle.fill": "cat_other_exp",
        "plus.circle.fill": "cat_inc_other",
        "exclamationmark.triangle.fill": "finance_fine",
        "arrow.triangle.2.circlepath": "entity_cycle",
        "arrow.uturn.backward.circle.fill": "finance_repayment",
        "arrow.counterclockwise.circle.fill": "finance_refund",
        "arrow.left.circle.fill": "finance_transfer_in",
        "arrow.down.circle.fill": "income_borrow",
        "arrow.uturn.forward.circle.fill": "income_repay_in",
        "arrow.3.trianglepath": "income_secondhand",
        "arrow.right.circle.fill": "finance_transfer",
    ]

    static func linearAssetName(forSFSymbol name: String) -> String? {
        sfSymbolToLinearAsset[name]
    }

    static func resolvedIconName(_ name: String) -> String {
        sfSymbolToLinearAsset[name] ?? name
    }
}

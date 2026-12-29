import Foundation

/// 神经语音的中文多音字校准（仅用于合成输入，不改动字幕文本）。
///
/// 模型自带的 `lexicon.txt` 只覆盖有限的词组，未收录的常见词会退回单字默认读音，
/// 例如「教育」被读成 jiāo、「成绩」读成 jī、「部分」读成 bú。这里维护一份按语境
/// 补充的常用词表，合成前把多音字替换成同音且只有一个读音的常用字，让音素序列与
/// 词义一致；字幕与翻译结果仍显示原字，不做任何改写。
enum PolyphoneCorrector {
    /// 最长匹配优先，避免短词抢先命中长词的一部分。
    private static let overrides: [String: String] = [
        "伊斯兰教": "伊斯兰叫",
        "依山傍水": "依山镑水",
        "弹道导弹": "但道导但",
        "总参谋长": "总参谋掌",
        "意识形态": "意时形态",
        "文化教育": "文化叫育",
        "民办教师": "民办叫师",
        "组成部分": "组成部份",
        "绝大部分": "绝大部份",
        "一部分": "移部份",
        "上半场": "上半厂",
        "下意识": "下意时",
        "了不得": "叾不得",
        "养鸡场": "养鸡厂",
        "原种场": "原种厂",
        "古建筑": "古建住",
        "园艺场": "园艺厂",
        "基督教": "基督叫",
        "大部分": "大部份",
        "委员长": "委员掌",
        "审计长": "审计掌",
        "心脏病": "心葬病",
        "教务处": "叫务处",
        "教科书": "叫科书",
        "教练机": "叫练机",
        "教育厅": "叫育厅",
        "教育部": "叫育部",
        "曾医生": "增医生",
        "曾同学": "增同学",
        "曾女士": "增女士",
        "曾老师": "增老师",
        "有意识": "有意时",
        "检察长": "检察掌",
        "火箭弹": "火箭但",
        "理事长": "理事掌",
        "秘书长": "秘书掌",
        "花岗岩": "花港岩",
        "荷兰人": "河兰人",
        "一一": "祎祎",
        "一会": "移会",
        "一只": "一支",
        "一样": "移样",
        "上岗": "上港",
        "下岗": "下港",
        "下跌": "下爹",
        "不惜": "餢惜",
        "业绩": "业既",
        "两场": "两厂",
        "主场": "主厂",
        "之一": "之祎",
        "乐剧": "月剧",
        "乐声": "月声",
        "乐盲": "月盲",
        "乐符": "月符",
        "乐评": "月评",
        "乡长": "乡掌",
        "乾坤": "前坤",
        "乾隆": "前隆",
        "事迹": "事既",
        "五一": "五祎",
        "传出": "船出",
        "传到": "船到",
        "传来": "船来",
        "传给": "船给",
        "传销": "船销",
        "依据": "祎据",
        "全长": "全掌",
        "分属": "分蜀",
        "功绩": "功既",
        "加筑": "加住",
        "区长": "区掌",
        "十一": "十祎",
        "厅长": "厅掌",
        "古迹": "古既",
        "只差": "只姹",
        "史迹": "史既",
        "唯一": "唯祎",
        "场上": "厂上",
        "大跌": "大爹",
        "姓曾": "姓增",
        "字迹": "字既",
        "客场": "客厂",
        "室长": "室掌",
        "密切": "密鍥",
        "属下": "蜀下",
        "属于": "蜀于",
        "属实": "蜀实",
        "属性": "蜀性",
        "岗亭": "港亭",
        "岗位": "港位",
        "岗哨": "港哨",
        "差生": "姹生",
        "差评": "姹评",
        "帆船": "翻船",
        "常识": "常时",
        "弹片": "但片",
        "弹道": "但道",
        "心脏": "心葬",
        "怜惜": "连惜",
        "意识": "意时",
        "成绩": "成既",
        "战绩": "战既",
        "探究": "探揪",
        "政绩": "政既",
        "教主": "叫主",
        "教义": "叫义",
        "教众": "叫众",
        "教会": "叫会",
        "教养": "叫养",
        "教务": "叫务",
        "教员": "叫员",
        "教堂": "叫堂",
        "教士": "叫士",
        "教学": "叫学",
        "教师": "叫师",
        "教徒": "叫徒",
        "教授": "叫授",
        "教材": "叫材",
        "教案": "叫案",
        "教派": "叫派",
        "教皇": "叫皇",
        "教练": "叫练",
        "教育": "叫育",
        "教训": "叫训",
        "教诲": "叫诲",
        "曾家": "增家",
        "曾总": "增总",
        "曾某": "增某",
        "曾氏": "增氏",
        "本场": "本厂",
        "楼长": "楼掌",
        "深究": "深揪",
        "渔场": "渔厂",
        "球场": "球厂",
        "痕迹": "痕既",
        "究竟": "揪竟",
        "站岗": "站港",
        "第一": "第祎",
        "筑城": "住城",
        "纯属": "纯蜀",
        "终究": "终揪",
        "统一": "统祎",
        "绩优": "既优",
        "绩效": "既效",
        "考究": "考揪",
        "肝脏": "肝葬",
        "肾脏": "肾葬",
        "胜迹": "胜既",
        "脏腑": "葬腑",
        "荷兰": "河兰",
        "荷花": "河花",
        "营长": "营掌",
        "薄纸": "雹纸",
        "薄被": "雹被",
        "衣服": "祎服",
        "衣着": "衣籗",
        "衣食": "祎食",
        "讲究": "讲揪",
        "足迹": "足既",
        "跌停": "爹停",
        "跌幅": "爹幅",
        "跌破": "爹破",
        "踪迹": "踪既",
        "车长": "车掌",
        "轨迹": "轨既",
        "返岗": "返港",
        "这场": "这厂",
        "迹象": "既象",
        "遗迹": "遗既",
        "那场": "那厂",
        "部分": "部份",
        "部将": "部匠",
        "部落": "餢落",
        "长胖": "掌胖",
        "长高": "掌高",
        "马场": "马厂",
    ]

    private static let maxPhraseLength = overrides.keys.map(\.count).max() ?? 0

    /// 返回适合送入神经语音合成的文本：只替换读音，不改变标点与其它字符。
    static func correct(_ text: String) -> String {
        guard !text.isEmpty, maxPhraseLength > 1 else { return text }
        let characters = Array(text)
        var result = ""
        result.reserveCapacity(text.count)
        var index = 0
        while index < characters.count {
            var matched: String?
            let remaining = characters.count - index
            let longest = min(maxPhraseLength, remaining)
            if longest >= 2 {
                var length = longest
                while length >= 2 {
                    let candidate = String(characters[index..<(index + length)])
                    if let replacement = overrides[candidate] {
                        matched = replacement
                        result += replacement
                        index += length
                        break
                    }
                    length -= 1
                }
            }
            if matched == nil {
                result.append(characters[index])
                index += 1
            }
        }
        return result
    }
}

/// 播报去重：只作用于送入 TTS 的文本，字幕与翻译原文保持不变。
/// 折叠口头重复 / 识别抖动产生的连续重复，例如
/// 「gogogogogog」→「go」、「okokokokokok」→「ok」、「好的好的好的」→「好的」、
/// 「go go go go」→「go」。完整重复需达到 3 次才折叠，避免误伤「妈妈」「研究研究」「bye bye」等正常叠词。
enum SpeechRepeatFilter {
    static func collapse(_ text: String) -> String {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return text }

        // 1. 空格分隔的整词重复：连续 3 次及以上只保留一个（忽略大小写）。
        var deduped: [String] = []
        var index = 0
        while index < tokens.count {
            let key = tokens[index].lowercased()
            var end = index + 1
            while end < tokens.count, tokens[end].lowercased() == key { end += 1 }
            if end - index >= 3 {
                deduped.append(tokens[index])
            } else {
                deduped.append(contentsOf: tokens[index..<end])
            }
            index = end
        }

        // 2. 词内无空格连写重复（拉丁词 / 中文短句）。
        return deduped.map(collapseInToken).joined(separator: " ")
    }

    private static func collapseInToken(_ token: String) -> String {
        let characters = Array(token)
        // 至少 3 个长度 ≥2 的重复单元才会折叠，短词直接跳过。
        guard characters.count >= 6 else { return token }
        var output = ""
        var index = 0
        while index < characters.count {
            if let run = repeatedRun(in: characters, from: index) {
                output += run.unit
                index += run.consumed
            } else {
                output.append(characters[index])
                index += 1
            }
        }
        return output
    }

    private static func repeatedRun(in characters: [Character], from start: Int) -> (unit: String, consumed: Int)? {
        let remainingCount = characters.count - start
        guard remainingCount >= 6 else { return nil }
        // 允许单元长度到剩余长度的一半：兼容「好的，好的，好的」这类末尾缺一次标点的写法。
        let maxUnitLength = min(16, remainingCount / 2)
        guard maxUnitLength >= 2 else { return nil }

        for unitLength in 2...maxUnitLength {
            let unit = String(characters[start..<(start + unitLength)])
            // 单元必须包含字母 / 数字（中文算字母），避免折叠纯标点。
            guard unit.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            let unitLower = Array(unit.lowercased())
            guard unitLower.count == unitLength else { continue }

            var repeats = 1
            var position = start + unitLength
            while position + unitLength <= characters.count {
                let next = String(characters[position..<(position + unitLength)]).lowercased()
                guard next == String(unitLower) else { break }
                repeats += 1
                position += unitLength
            }

            // 末尾残留的半个单元（如 gogogogogog 最后多出的 g）也算作一次未说完的重复。
            let leftover = characters.count - position
            var hasPartialTail = false
            if leftover > 0, leftover < unitLength {
                let tail = String(characters[position..<characters.count]).lowercased()
                let tailChars = Array(tail)
                if tailChars.count == leftover, Array(unitLower.prefix(leftover)) == tailChars {
                    hasPartialTail = true
                }
            }

            let effectiveRepeats = repeats + (hasPartialTail ? 1 : 0)
            if effectiveRepeats >= 3 {
                let consumed = position - start + (hasPartialTail ? leftover : 0)
                return (trimTrailingPunctuation(unit), consumed)
            }
        }
        return nil
    }

    /// 重复单元末尾若带逗号等标点（如「好的，」），折叠后去掉尾部标点，避免播报停在逗号上。
    private static func trimTrailingPunctuation(_ unit: String) -> String {
        var result = unit
        while let last = result.last, !(last.isLetter || last.isNumber) {
            result.removeLast()
        }
        return result.isEmpty ? unit : result
    }
}

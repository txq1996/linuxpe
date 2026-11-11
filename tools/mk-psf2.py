#!/usr/bin/env python3
"""把 GNU Unifont 的 .hex 点阵转成 Linux 控制台用的 PSF2 字体。

⚠ 默认构建不使用这个脚本。它只是「在控制台上试中文」的实验工具：
  Linux 内核控制台字形上限是 512，装不下真实中文（65536 字形会被内核以
  EINVAL 拒绝），所以产物最多覆盖 ASCII + 约 400 个常用字，属于半吊子方案。
  本项目控制台一律英文，中文在 SSH 会话里提供。见 docs/troubleshooting.md 第 11 条。

用法:
    mk-psf2.py <unifont.hex> <输出.psf2> [--full | --common] [语料文件...]

    --full    收录 BMP 全部 65536 个码位（内核会拒绝，仅用于验证上限）
    --common  按 512 上限裁剪：ASCII + 框线 + 语料里的汉字 + 高频汉字
    语料文件  仓库里的脚本/文档，出现的字优先收录，保证系统自身文案不缺字

Unifont hex 格式:  <码位十六进制>:<点阵十六进制>
    32 个 hex 字符 = 8x16 字形（16 字节）
    64 个 hex 字符 = 16x16 字形（32 字节）

PSF2 结构（小端）:
    0   magic    72 B5 4A 86（按字节顺序写，不是 uint32 小端）
    4   version  0
    8   headersize 32
    12  flags    1 = 带 unicode 表
    16  length   字形数
    20  charsize 每字形字节数
    24  height
    28  width
    之后是字形数据，再之后是 unicode 表。

注意 unicode 表的格式：kbd 用的既不是 UTF-16 也不是固定 2 字节，
而是「每个字形一条 UTF-8 序列，用 0xFF 字节分隔」。
真实样本里能看到 `c2 a4 ff e2 98 ba ff`，即 U+00A4 与 U+263A 两条。
写成 UTF-16 会让 setfont 报 "Bad input file size"。
"""

import sys

PSF2_MAGIC = b"\x72\xb5\x4a\x86"
W = H = 16
CHARSIZE = W * H // 8  # 32 字节

# 常用汉字：按使用频率取前 N 个（GB2312 一级常用字大致覆盖日常阅读的 99%）
COMMON_HANZI = (
    "的一是不了在人有我他这个们中来上大为和国地到以说时要就出会可也你对生能而子那得于着下自之年过发后作里"
    "用道行所然家种事成方多经么去法学如都同现当没动面起看定天分还进好小部其些主样理心她本前开但因只从想实"
    "日军者意无力它与长把机十民第公此已工使情明性知全三又关点正业外将两高间由问很最重并物手应战向头文体政美"
    "相见被利什二等产或新己制身果加西斯月话合回特代内信表化老给世位次度门任常先海通教儿原东声提立及比员解水"
    "名真论处走义各入几口认条平系气题活尔更别打女变四神总何电数安少报才结反受目太量再感建务做接必场件计管期"
    "市直德资命山金指克许统区保至队形社便空决治展马科司五基眼书非则听白却界达光放强即像难且权思王象完设式色"
    "路记南品住告类求据程北边死张该交规万取拉格望觉术领共确传师观清今切院让识候带导争运笑飞风步改收根干造言"
    "联持组每济车亲极林服快办议往元英士证近失转夫令准布始怎呢存未远叫台单影具罗字爱击流备兵连调深商算质团集"
    "百需价花党华城石级整府离况亚请技际约示复病息究线似官火断精满支视消越器容照须九增研写称企八功吗包片史委"
    "乎查轻易早曾除农找装广显吧阿李标谈吃图念六引历首医局突专费号尽另周较注语仅考落青随选列武红响虽推势参希"
    "古众构房半节土投某案黑维革划敌致陈律足态护七兴派孩验责营星够章音跟志底站严巴例防族供效续施留讲型料终答"
    "紧黄绝奇察母京段依批群项故按河米围江织害斗双境客纪采举杀攻父苏密低朝友诉止细愿千值仍男钱破网热助倒育属"
    "坐帝限船脸职速刻乐否刚威毛状率甚独球般普怕弹校苦创假久错承印晚兰试股拿脑预谁益阳若哪微尼继送急血惊伤素"
    "药适波夜省初喜卫源食险待述陆习置居劳财环排福纳欢雷警获模充负云停木游龙树疑层冷洲冲射略范竟句室异激汉村"
    "哈策演简卡罪判担州静退既衣您宗积余痛检差富灵协角占配征修皮挥胜降阶审沉坚善妈刘读啊超免压银买皇养伊怀执"
    "副乱抗犯追帮宣佛岁航优怪香著田铁控税左右份穿艺背阵草脚概恶块顿敢守酒岛托央户烈洋哥索胡款靠评版宝座释景"
    "顾弟登货互付伯慢欧换闻危忙核暗姐介坏讨丽良序升监临亮露永呼味野架域沙掉括舰鱼杂误湾吉减编楚肯测败屋跑梦"
    "散温困剑渐封救贵枪缺楼县尚毫移娘朋画班智亦耳恩短掌恐遗固席松秘谢鲁遇康虑幸均销钟诗藏赶剧票损忽巨炮旧端"
    "探湖录叶春乡附吸予礼港雨呀板庭妇归睛饭额含顺输摇招婚脱补谓督毒油疗旅泽材灭逐莫笔亡鲜词圣择寻厂睡博勒烟"
    "授诺伦岸奥唐卖俄炸载洛健堂旁宫喝借君禁阴园谋宋避抓荣姑孙逃牙束跳顶玉镇雪午练迫爷篇肉嘴馆遍凡础洞卷坦牛"
    "宁纸诸训私庄祖丝翻暴森塔默握戏隐熟骨访弱蒙歌店鬼软典欲萨伙遭盘爸扩盖弄雄稳忘亿刺拥徒姆杨齐赛趣曲刀床迎"
    "冰虚玩析窗醒妻透购替塞努休虎扬途侵刑绿兄迅套贸毕唯谷轮库迹尤竞街促延震弃甲伟麻川申缓潜闪售灯针哲络抵朱"
    "埃抱鼓植纯夏忍页杰筑折郑贝尊吴秀混臣雅振染盛怒舞圆搞狂措姓残秋培迷诚宽宇猛摆梅毁伸摩盟末乃悲拍丁赵项阳"
    "菜预园编印油章危练笔触针助刺简钟洋托训纸诺伦岸奥唐卖俄炸载洛健堂旁宫喝借君禁阴园谋宋避抓荣姑孙逃牙束跳"
)


def parse_hex(path):
    glyphs = {}
    with open(path, "r", errors="ignore") as f:
        for line in f:
            line = line.strip()
            if not line or ":" not in line:
                continue
            cp_s, data_s = line.split(":", 1)
            try:
                cp = int(cp_s, 16)
            except ValueError:
                continue
            if cp > 0xFFFF:
                continue
            try:
                raw = bytes.fromhex(data_s)
            except ValueError:
                continue
            if len(raw) == 16:              # 8x16 → 放进 16x16 的左半边
                wide = bytearray(W * H // 8)
                for row in range(H):
                    wide[row * 2] = raw[row]
                raw = bytes(wide)
            if len(raw) != CHARSIZE:
                continue
            glyphs[cp] = raw
    return glyphs


def build(glyphs, codepoints):
    n = len(codepoints)
    # magic 按字节原样写；其余字段小端
    header = (
        PSF2_MAGIC
        + (0).to_bytes(4, "little")        # version
        + (32).to_bytes(4, "little")       # headersize
        + (1).to_bytes(4, "little")        # flags: 带 unicode 表
        + n.to_bytes(4, "little")          # charcount
        + CHARSIZE.to_bytes(4, "little")   # charsize
        + H.to_bytes(4, "little")          # height
        + W.to_bytes(4, "little")          # width
    )
    body = bytearray()
    table = bytearray()
    for cp in codepoints:
        body += glyphs.get(cp, bytes(CHARSIZE))
        # 每个字形一条 UTF-8 序列，0xFF 分隔；无映射就只写分隔符
        # 0xD800-0xDFFF 是代理区，不能编码成 UTF-8，跳过
        if cp and not (0xD800 <= cp <= 0xDFFF):
            table += chr(cp).encode("utf-8")
        table.append(0xFF)
    return bytes(header + body + table)


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 1
    src, dst = sys.argv[1], sys.argv[2]
    mode = sys.argv[3] if len(sys.argv) > 3 else "--common"
    corpus = sys.argv[4:]

    glyphs = parse_hex(src)

    if mode == "--full":
        cps = [c for c in range(0x10000)]
    else:
        # 控制台字形上限 512，按优先级分配：
        # ASCII → 框线 → 语料里实际出现的字 → 高频汉字
        cps = []
        seen = set()

        def add(ch_or_cp):
            o = ch_or_cp if isinstance(ch_or_cp, int) else ord(ch_or_cp)
            if o not in seen and len(cps) < 512:
                seen.add(o)
                cps.append(o)

        for c in range(0x20, 0x7F):
            add(c)
        for ch in "─│┌┐└┘├┤┬┴┼═║╔╗╚╝▲▼◀▶●○■□★☆":
            add(ch)

        # 仓库里的脚本/文档是系统自己会输出的中文，必须全部覆盖
        for path in corpus:
            try:
                with open(path, "r", errors="ignore") as f:
                    for ch in f.read():
                        if ord(ch) > 0x7F:
                            add(ch)
            except OSError:
                pass

        for ch in COMMON_HANZI:
            add(ch)

    data = build(glyphs, cps)
    with open(dst, "wb") as f:
        f.write(data)
    print(f"{dst}: {len(cps)} 个字形, {len(data)} 字节, 源里可用字形 {len(glyphs)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

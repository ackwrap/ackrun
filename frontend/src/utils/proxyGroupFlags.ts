import atlas from "../../../packages/ackwrap_ui/assets/flags/regions.png";

// The region names follow the quick-setup templates in node_group.go.
const regionLabels = [
  ["HK", "香港", "hong kong", "hongkong"],
  ["TW", "台湾", "台灣", "臺灣", "taiwan"],
  ["CN", "中国", "中國", "china"],
  ["MO", "澳门", "澳門", "macau", "macao"],
  ["JP", "日本", "japan"],
  ["KR", "韩国", "韓國", "south korea", "korea"],
  ["SG", "新加坡", "singapore"],
  ["IN", "印度", "india"],
  ["TH", "泰国", "泰國", "thailand"],
  ["VN", "越南", "vietnam"],
  ["PH", "菲律宾", "菲律賓", "philippines"],
  ["MY", "马来西亚", "馬來西亞", "malaysia"],
  ["ID", "印度尼西亚", "印度尼西亞", "印尼", "indonesia"],
  ["US", "美国", "美國", "united states", "america"],
  ["CA", "加拿大", "canada"],
  ["BR", "巴西", "brazil"],
  ["AR", "阿根廷", "argentina"],
  ["MX", "墨西哥", "mexico"],
  ["GB", "英国", "英國", "united kingdom", "britain"],
  ["FR", "法国", "法國", "france"],
  ["DE", "德国", "德國", "germany"],
  ["NL", "荷兰", "荷蘭", "netherlands"],
  ["CH", "瑞士", "switzerland"],
  ["SE", "瑞典", "sweden"],
  ["NO", "挪威", "norway"],
  ["FI", "芬兰", "芬蘭", "finland"],
  ["DK", "丹麦", "丹麥", "denmark"],
  ["IT", "意大利", "義大利", "italy"],
  ["ES", "西班牙", "spain"],
  ["PT", "葡萄牙", "portugal"],
  ["PL", "波兰", "波蘭", "poland"],
  ["RU", "俄罗斯", "俄羅斯", "russia"],
  ["TR", "土耳其", "turkey", "türkiye"],
  ["AU", "澳大利亚", "澳大利亞", "澳洲", "australia"],
  ["NZ", "新西兰", "紐西蘭", "new zealand"],
  ["ZA", "南非", "south africa"],
  ["AE", "阿联酋", "阿聯酋", "united arab emirates", "uae"],
  ["IL", "以色列", "israel"],
] as const;
const regionByLabel = new Map<string, string>(
  regionLabels.flatMap(([code, ...labels]) =>
    labels.map((label) => [label, code] as const),
  ),
);

// Nonempty cells in the 26×26 Twemoji atlas, including non-ISO regions.
const atlasRegions = new Set(
  (
    "AC AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ " +
    "BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ " +
    "CA CC CD CF CG CH CI CK CL CM CN CO CP CR CU CV CW CX CY CZ " +
    "DE DG DJ DK DM DO DZ EA EC EE EG EH ER ES ET EU " +
    "FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY " +
    "HK HM HN HR HT HU IC ID IE IL IM IN IO IQ IR IS IT JE JM JO JP " +
    "KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY " +
    "MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ " +
    "NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY " +
    "QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ " +
    "TA TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM UN US UY UZ " +
    "VA VC VE VG VI VN VU WF WS XK YE YT ZA ZM ZW"
  ).split(" "),
);

export function proxyGroupRegion(name: string): string | undefined {
  for (const [emoji] of name.matchAll(/\p{Regional_Indicator}{2}/gu)) {
    const code = String.fromCharCode(
      ...Array.from(emoji, (char) => char.codePointAt(0)! - 0x1f1e6 + 65),
    );
    if (atlasRegions.has(code)) return code;
  }
  const label = name
    .trim()
    .replace(/(?:节点|節點|\s+(?:nodes?|proxies))$/i, "")
    .trim()
    .toLowerCase();
  return regionByLabel.get(label);
}

export function proxyGroupFlagStyle(code: string) {
  const x = ((code.charCodeAt(0) - 65) / 25) * 100;
  const y = ((code.charCodeAt(1) - 65) / 25) * 100;
  return {
    backgroundImage: `url("${atlas}")`,
    backgroundPosition: `${x}% ${y}%`,
    backgroundSize: "2600% 2600%",
  };
}

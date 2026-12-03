import 'package:ackwrap_ui/ackwrap_ui.dart';

// The region names follow the quick-setup templates in node_group.go.
const _regionLabels = {
  'HK': ['香港', 'hong kong', 'hongkong'],
  'TW': ['台湾', '台灣', '臺灣', 'taiwan'],
  'CN': ['中国', '中國', 'china'],
  'MO': ['澳门', '澳門', 'macau', 'macao'],
  'JP': ['日本', 'japan'],
  'KR': ['韩国', '韓國', 'south korea', 'korea'],
  'SG': ['新加坡', 'singapore'],
  'IN': ['印度', 'india'],
  'TH': ['泰国', '泰國', 'thailand'],
  'VN': ['越南', 'vietnam'],
  'PH': ['菲律宾', '菲律賓', 'philippines'],
  'MY': ['马来西亚', '馬來西亞', 'malaysia'],
  'ID': ['印度尼西亚', '印度尼西亞', '印尼', 'indonesia'],
  'US': ['美国', '美國', 'united states', 'america'],
  'CA': ['加拿大', 'canada'],
  'BR': ['巴西', 'brazil'],
  'AR': ['阿根廷', 'argentina'],
  'MX': ['墨西哥', 'mexico'],
  'GB': ['英国', '英國', 'united kingdom', 'britain'],
  'FR': ['法国', '法國', 'france'],
  'DE': ['德国', '德國', 'germany'],
  'NL': ['荷兰', '荷蘭', 'netherlands'],
  'CH': ['瑞士', 'switzerland'],
  'SE': ['瑞典', 'sweden'],
  'NO': ['挪威', 'norway'],
  'FI': ['芬兰', '芬蘭', 'finland'],
  'DK': ['丹麦', '丹麥', 'denmark'],
  'IT': ['意大利', '義大利', 'italy'],
  'ES': ['西班牙', 'spain'],
  'PT': ['葡萄牙', 'portugal'],
  'PL': ['波兰', '波蘭', 'poland'],
  'RU': ['俄罗斯', '俄羅斯', 'russia'],
  'TR': ['土耳其', 'turkey', 'türkiye'],
  'AU': ['澳大利亚', '澳大利亞', '澳洲', 'australia'],
  'NZ': ['新西兰', '紐西蘭', 'new zealand'],
  'ZA': ['南非', 'south africa'],
  'AE': ['阿联酋', '阿聯酋', 'united arab emirates', 'uae'],
  'IL': ['以色列', 'israel'],
};
final _regionByLabel = {
  for (final entry in _regionLabels.entries)
    for (final label in entry.value) label: entry.key,
};
final _suffix = RegExp(
  r'(?:节点|節點|\s+(?:nodes?|proxies))$',
  caseSensitive: false,
);

String? proxyGroupRegion(String name) {
  final explicit = AckwrapCountryFlag.firstCodeInText(name);
  final label = name.trim().replaceFirst(_suffix, '').trim().toLowerCase();
  return explicit ?? _regionByLabel[label];
}

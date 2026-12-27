String extractIndianPhoneDigits(String raw) {
  String s = raw.toLowerCase();
  const Map<String, String> words = <String, String>{
    'zero': '0',
    'oh': '0',
    'o': '0',
    'one': '1',
    'two': '2',
    'to': '2',
    'too': '2',
    'three': '3',
    'four': '4',
    'for': '4',
    'five': '5',
    'six': '6',
    'seven': '7',
    'eight': '8',
    'ate': '8',
    'nine': '9',
  };

  // Expand "triple <word/digit>" and "double <word/digit>"
  s = s.replaceAllMapped(
    RegExp(r'\btriple\s+([a-z0-9]+)\b'),
    (Match m) {
      final String tok = m.group(1) ?? '';
      final String d = words[tok] ?? (RegExp(r'^[0-9]$').hasMatch(tok) ? tok : '');
      return d.isNotEmpty ? '$d$d$d' : tok;
    },
  );
  s = s.replaceAllMapped(
    RegExp(r'\bdouble\s+([a-z0-9]+)\b'),
    (Match m) {
      final String tok = m.group(1) ?? '';
      final String d = words[tok] ?? (RegExp(r'^[0-9]$').hasMatch(tok) ? tok : '');
      return d.isNotEmpty ? '$d$d' : tok;
    },
  );

  // Convert remaining spoken digit words
  words.forEach((String w, String d) {
    if (w.length > 1) {
      s = s.replaceAll(RegExp('\\b$w\\b'), d);
    }
  });

  return s.replaceAll(RegExp(r'[^0-9]'), '');
}
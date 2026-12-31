// 本机受限稿的第一道筛查。不能替代本人检查和人工审核。
bool validNote(String text) =>
    text.trim().isNotEmpty &&
    text.length <= 300 &&
    RegExp(r'^[\u4e00-\u9fff，。！？、；（） ]+$').hasMatch(text) &&
    !RegExp(
      '儿童|宝宝|幼儿|孩子|小孩|姓名|学校|地址|住址|电话|身份证|快递|订单|附件|照片|病历|定位|门牌|小区|联系人|收件|班级|学号|幼稚园',
    ).hasMatch(text);

bool shareable(Map<String, dynamic> row, int current, int expected) =>
    current == expected &&
    (row['photo'] is String) != (row['video'] is String) &&
    (row['journalPeople'] == null ||
        row['journalPeople'] is Map && (row['journalPeople'] as Map).isEmpty) &&
    ![
      'memberKey',
      'attachments',
      'attachment',
      'childId',
      'child',
      'address',
      'permissions',
      'revoked',
      'viewOnly',
      'preview',
      'exportAllowed',
      'expiresAt',
      'trashedAt',
    ].any((k) => row[k] != null);

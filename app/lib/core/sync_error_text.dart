/// Human-readable explanation and actionable suggestion for a sync error.
///
/// Raw exceptions such as `TimeoutException after 0:02:00.000000: Future not
/// completed` or `SocketException: Connection refused` must never be shown
/// verbatim to users.
class SyncErrorAdvice {
  const SyncErrorAdvice(this.title, this.reason, this.suggestion);

  final String title;
  final String reason;
  final String suggestion;
}

SyncErrorAdvice explainSyncError(Object? raw) {
  final text = (raw ?? '').toString().trim();
  final lower = text.toLowerCase();

  if (text.isEmpty) {
    return const SyncErrorAdvice(
      '同步未完成',
      '服务器暂时没有返回明确原因。',
      '请确认网络连接正常后点击「重试」。',
    );
  }
  if (text.contains('尚未登录')) {
    return const SyncErrorAdvice(
      '还未登录云同步账号',
      '当前设备没有保存云同步的登录信息。',
      '请点击下方「登录云同步」或「编辑账户与同步目录」完成登录。',
    );
  }
  if (lower.contains('timeout') ||
      text.contains('超时') ||
      lower.contains('timed out')) {
    return const SyncErrorAdvice(
      '连接服务器超时',
      '与同步服务器建立连接或等待响应超时，通常是网络不稳定或远程访问通道暂时拥堵。',
      '请检查本机网络与 NAS 远程访问是否在线，稍候点击「重试」。',
    );
  }
  if (text.contains('账户或密码错误') ||
      lower.contains('401') ||
      lower.contains('unauthorized')) {
    return const SyncErrorAdvice(
      '账号或密码不正确',
      '同步服务器拒绝了当前账户的登录凭据，或密码已被修改。',
      '请点击「编辑账户与同步目录」重新输入正确的账户和密码。',
    );
  }
  if (text.contains('远程 WebDAV 暂未放行') ||
      lower.contains('fn connect') ||
      lower.contains('404') ||
      lower.contains('403') ||
      lower.contains('405')) {
    return SyncErrorAdvice(
      '远程访问权限未放行',
      text.length > 180 ? '${text.substring(0, 180)}…' : text,
      '请在 NAS 的「系统设置 → 远程访问」中允许通过远程访问 WebDAV 服务，并确认 WebDAV 可见文件夹已勾选。',
    );
  }
  if (text.contains('读写权限') || lower.contains('forbidden')) {
    return const SyncErrorAdvice(
      '文件夹读写权限不足',
      '当前账户对同步目录没有写入或读取权限。',
      '请在 NAS 共享文件夹权限中给该账户开启读写权限，或换一个可写的同步目录。',
    );
  }
  if (text.contains('同步目录') || text.contains('父目录不存在') || lower.contains('409')) {
    return SyncErrorAdvice(
      '同步目录不可用',
      text.length > 180 ? '${text.substring(0, 180)}…' : text,
      '请打开「编辑账户与同步目录」核对目录名称，或恢复默认目录后重试。',
    );
  }
  if (lower.contains('socketexception') ||
      lower.contains('connection refused') ||
      lower.contains('failed host lookup') ||
      lower.contains('network is unreachable') ||
      text.contains('无法连接')) {
    return const SyncErrorAdvice(
      '无法连接到同步服务器',
      '网络请求未能到达同步服务器，可能是当前无网络、地址无法解析或服务器离线。',
      '请确认设备已联网、同步服务器地址可访问后点击「重试」。',
    );
  }
  if (lower.contains('certificate') || lower.contains('handshake') || text.contains('证书')) {
    return const SyncErrorAdvice(
      '安全证书校验未通过',
      '服务器 HTTPS 证书不被信任，或设备系统时间不准确。',
      '请检查本机日期时间是否正确，并确认服务器证书在有效期内。',
    );
  }
  if (lower.contains('exception') ||
      lower.contains('errno') ||
      lower.contains('http') ||
      text.contains('Error')) {
    return SyncErrorAdvice(
      '同步请求出现异常',
      '服务器或网络返回了异常响应（${text.length > 90 ? '${text.substring(0, 90)}…' : text}）。',
      '请稍后点击「重试」；若多次失败，可检查同步服务器地址与目录配置。',
    );
  }
  return SyncErrorAdvice(
    '同步未完成',
    text,
    '请检查网络与服务器状态后点击「重试」。',
  );
}

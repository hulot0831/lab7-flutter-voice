import 'package:material_ui/material_ui.dart';

/// 七分类配色（与服务端 CATEGORIES 对齐）。
Color categoryColor(String category) {
  switch (category) {
    case '工作':
      return const Color(0xFF2563EB);
    case '学习':
      return const Color(0xFF7C3AED);
    case '健康':
      return const Color(0xFF059669);
    case '家庭':
      return const Color(0xFFEA580C);
    case '财务':
      return const Color(0xFFB45309);
    case '旅行':
      return const Color(0xFF0891B2);
    default:
      return const Color(0xFF64748B);
  }
}

/// 统一圆角卡片容器。
class AppCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final VoidCallback? onTap;

  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final card = Card(
      color: color ?? Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE6EAF2)),
      ),
      child: Padding(padding: padding, child: child),
    );
    if (onTap == null) return card;
    return InkWell(borderRadius: BorderRadius.circular(16), onTap: onTap, child: card);
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, top: 4),
      child: Row(
        children: [
          Container(width: 4, height: 18, decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.primary,
            borderRadius: BorderRadius.circular(2),
          )),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          ?trailing,
        ],
      ),
    );
  }
}

enum BannerKind { info, success, warning, error }

class StatusBanner extends StatelessWidget {
  final BannerKind kind;
  final String text;
  const StatusBanner({super.key, required this.kind, required this.text});

  @override
  Widget build(BuildContext context) {
    final (bg, fg, icon) = switch (kind) {
      BannerKind.info => (const Color(0xFFEAF1FE), const Color(0xFF1D4ED8), Icons.info_outline),
      BannerKind.success => (const Color(0xFFE7F7EF), const Color(0xFF047857), Icons.check_circle_outline),
      BannerKind.warning => (const Color(0xFFFDF3E2), const Color(0xFFB45309), Icons.warning_amber_rounded),
      BannerKind.error => (const Color(0xFFFDECEC), const Color(0xFFB91C1C), Icons.error_outline),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: fg, fontSize: 13.5, height: 1.45))),
        ],
      ),
    );
  }
}

class LoadingView extends StatelessWidget {
  final String? label;
  const LoadingView({super.key, this.label});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            if (label != null) ...[const SizedBox(height: 12), Text(label!)],
          ],
        ),
      ),
    );
  }
}

class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  const EmptyView({super.key, this.icon = Icons.inbox_outlined, required this.title, this.subtitle, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: const Color(0xFF9AA7BD)),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFF475569))),
            if (subtitle != null) ...[
              const SizedBox(height: 6),
              Text(subtitle!, textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, color: Color(0xFF7B879C), height: 1.5)),
            ],
            if (action != null) ...[const SizedBox(height: 14), action!],
          ],
        ),
      ),
    );
  }
}

class ErrorRetryView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const ErrorRetryView({super.key, required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 42, color: Color(0xFFB91C1C)),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13.5, color: Color(0xFF7F1D1D), height: 1.5)),
            const SizedBox(height: 14),
            OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('重试')),
          ],
        ),
      ),
    );
  }
}

/// 手机/桌面自适应的页面滚动容器：限制最大宽度，可选下拉刷新。
Widget pageScrollView({
  required List<Widget> children,
  Future<void> Function()? onRefresh,
  EdgeInsets padding = const EdgeInsets.fromLTRB(20, 18, 20, 30),
}) {
  final list = ListView(
    padding: padding,
    physics: const AlwaysScrollableScrollPhysics(),
    children: children,
  );
  return Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1000),
      child: onRefresh == null ? list : RefreshIndicator(onRefresh: onRefresh, child: list),
    ),
  );
}

/// 删除确认对话框，返回用户是否确认。
Future<bool> confirmDelete(BuildContext context, {required String title, required String content}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('删除'),
        ),
      ],
    ),
  );
  return ok == true;
}

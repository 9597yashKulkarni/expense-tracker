import 'package:flutter/material.dart';

import '../theme/spacing.dart';

/// Labelled block with consistent spacing above the child.
class PageSection extends StatelessWidget {
  const PageSection({
    super.key,
    required this.title,
    this.subtitle,
    this.child,
    this.bottomGap = kSpaceSection,
  });

  final String title;
  final String? subtitle;
  final Widget? child;
  final double bottomGap;

  @override
  Widget build(BuildContext context) {
    final subtitleStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          height: 1.4,
        );

    return Padding(
      padding: EdgeInsets.only(bottom: bottomGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: subtitleStyle),
          ],
          if (child != null) ...[
            const SizedBox(height: kSpaceTight),
            child!,
          ],
        ],
      ),
    );
  }
}

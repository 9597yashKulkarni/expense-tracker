import 'package:flutter/material.dart';

/// Material-style adaptive breakpoints tuned for finance dashboards.
enum LayoutTier { compact, medium, expanded }

const double kCompactMax = 839;
const double kMediumMax = 1199;
const double kContentMaxCompact = 600;
const double kContentMaxMedium = 960;
const double kContentMaxExpanded = 1280;

LayoutTier layoutTierForWidth(double width) {
  if (width >= kMediumMax + 1) return LayoutTier.expanded;
  if (width >= kCompactMax + 1) return LayoutTier.medium;
  return LayoutTier.compact;
}

LayoutTier layoutTierOf(BuildContext context) {
  return layoutTierForWidth(MediaQuery.sizeOf(context).width);
}

double contentMaxWidth(LayoutTier tier) {
  switch (tier) {
    case LayoutTier.compact:
      return kContentMaxCompact;
    case LayoutTier.medium:
      return kContentMaxMedium;
    case LayoutTier.expanded:
      return kContentMaxExpanded;
  }
}

/// Centers page content on large screens instead of stretching edge-to-edge.
class AdaptiveContent extends StatelessWidget {
  const AdaptiveContent({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final tier = layoutTierOf(context);
    final maxW = contentMaxWidth(tier);
    final horizontal = tier == LayoutTier.compact ? 16.0 : 24.0;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: Padding(
          padding:
              padding ?? EdgeInsets.fromLTRB(horizontal, 20, horizontal, 40),
          child: child,
        ),
      ),
    );
  }
}

/// Wide data tables: vertical + horizontal scroll (avoids viewport overflow).
class ScrollableTableFrame extends StatelessWidget {
  const ScrollableTableFrame({
    super.key,
    required this.table,
    this.minWidth = 1080,
  });

  final Widget table;
  final double minWidth;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: minWidth),
          child: SingleChildScrollView(
            scrollDirection: Axis.vertical,
            child: table,
          ),
        ),
      ),
    );
  }
}

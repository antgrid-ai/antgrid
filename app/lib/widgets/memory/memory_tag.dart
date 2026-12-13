import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

class MemoryTag extends StatelessWidget {
  const MemoryTag({
    super.key,
    required this.label,
    this.filled = false,
  });

  final String label;
  final bool filled;

  @override
  Widget build(BuildContext context) => CarbonTag(
    label: label,
    size: CarbonTagSize.small,
    color: filled ? CarbonTagColor.highContrast : CarbonTagColor.gray,
  );
}

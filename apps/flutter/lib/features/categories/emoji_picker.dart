import 'package:flutter/material.dart';

const List<String> kCategoryEmojis = [
  '🍽️', '🛒', '🍔', '☕', '🍺', '🚗', '⛽', '🚌', '✈️', '🏠',
  '💡', '📱', '🌐', '🎬', '🎮', '🎵', '👕', '💄', '💊', '🏥',
  '🎓', '📚', '🐶', '🎁', '💼', '💰', '📈', '🏦', '🧾', '🔧',
  '🏋️', '🧘', '👶', '🛠️', '🧹', '🚕', '🏖️', '🎉', '❤️', '📦',
];

/// Emoji grid plus a free-text field so any icon can be used.
class EmojiPicker extends StatelessWidget {
  const EmojiPicker({super.key, required this.controller, this.onChanged});

  final TextEditingController controller;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final e in kCategoryEmojis)
              InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  controller.text = e;
                  onChanged?.call();
                },
                child: Container(
                  width: 36,
                  height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: controller.text == e ? scheme.primaryContainer : null,
                  ),
                  child: Text(e, style: const TextStyle(fontSize: 20)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          maxLength: 4,
          onChanged: (_) => onChanged?.call(),
          decoration: const InputDecoration(
            labelText: 'Or type any emoji / symbol',
            counterText: '',
          ),
        ),
      ],
    );
  }
}

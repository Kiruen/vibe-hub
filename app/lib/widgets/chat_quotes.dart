import 'package:flutter/material.dart';

typedef DraftQuote = ({String author, String text});

const _quoteBlue = Color(0xFF8BC5FF);
const _muted = Color(0xFFADC1D4);
const _radius = BorderRadius.all(Radius.circular(10));
final _whitespace = RegExp(r'\s+');

String _preview(String text) => text.replaceAll(_whitespace, ' ').trim();

class DraftQuoteStack extends StatelessWidget {
  const DraftQuoteStack({
    super.key,
    required this.quotes,
    required this.onEdit,
    required this.onRemove,
    this.onLocate,
  });

  final List<DraftQuote> quotes;
  final Future<void> Function(DraftQuote)? onEdit;
  final ValueChanged<DraftQuote>? onRemove;
  final ValueChanged<DraftQuote>? onLocate;

  void _openQuotes(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: const Color(0xFF1C1C1F),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, refresh) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.58,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                  child: Text(
                    '引用 · ${quotes.length} 条',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: quotes.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final quote = quotes[index];
                      return Material(
                        color: const Color(0xFF202C37),
                        borderRadius: _radius,
                        clipBehavior: Clip.antiAlias,
                        child: ListTile(
                          contentPadding: const EdgeInsets.only(
                            left: 12,
                            right: 4,
                          ),
                          horizontalTitleGap: 8,
                          minLeadingWidth: 16,
                          leading: const Icon(
                            Icons.edit_outlined,
                            size: 16,
                            color: _quoteBlue,
                          ),
                          title: Text(
                            '引用 ${index + 1} · ${quote.author}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _quoteBlue,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            _preview(quote.text),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Color(0xFFE4E4E7),
                              fontSize: 13,
                            ),
                          ),
                          onTap: onLocate == null
                              ? () async {
                                  await onEdit?.call(quote);
                                  if (sheetContext.mounted) refresh(() {});
                                }
                              : () {
                                  Navigator.pop(sheetContext);
                                  onLocate!(quote);
                                },
                          onLongPress: onEdit == null
                              ? null
                              : () async {
                                  await onEdit!(quote);
                                  if (sheetContext.mounted) {
                                    refresh(() {});
                                  }
                                },
                          trailing: IconButton(
                            icon: const Icon(
                              Icons.close_rounded,
                              size: 17,
                              color: _muted,
                            ),
                            tooltip: '移除引用 ${index + 1}',
                            onPressed: onRemove == null
                                ? null
                                : () {
                                    onRemove!(quote);
                                    if (quotes.isEmpty) {
                                      Navigator.pop(sheetContext);
                                    } else {
                                      refresh(() {});
                                    }
                                  },
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (quotes.isEmpty) return const SizedBox.shrink();
    final first = quotes.first;
    final layers = (quotes.length - 1).clamp(0, 2);
    final shape = RoundedRectangleBorder(
      borderRadius: _radius,
      side: const BorderSide(color: Color(0xFF3A5269)),
    );
    final VoidCallback? open = layers > 0
        ? () => _openQuotes(context)
        : onLocate != null
        ? () => onLocate!(first)
        : onEdit == null
        ? null
        : () => onEdit!(first);
    return Stack(
      children: [
        for (var depth = layers; depth > 0; depth--)
          Positioned(
            key: ValueKey('quote-layer-$depth'),
            top: depth * 3.0,
            bottom: (layers - depth) * 3.0,
            left: depth * 5.0,
            right: depth * 5.0,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: depth == 1
                    ? const Color(0xFF26384B)
                    : const Color(0xFF202D3D),
                shape: shape,
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.only(bottom: layers * 3.0),
          child: Material(
            key: const ValueKey('quote-stack-front'),
            color: const Color(0xFF18232F),
            shape: shape,
            clipBehavior: Clip.antiAlias,
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: open,
                    onLongPress: layers == 0 && onEdit != null
                        ? () => onEdit!(first)
                        : null,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.format_quote_rounded,
                              size: 17,
                              color: _quoteBlue,
                            ),
                            const SizedBox(width: 5),
                            const Text(
                              '引用 1',
                              style: TextStyle(
                                color: _quoteBlue,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                _preview(first.text),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Color(0xFFE4E4E7),
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            if (layers > 0) ...[
                              const SizedBox(width: 8),
                              Text(
                                '${quotes.length} 条',
                                style: const TextStyle(
                                  color: _muted,
                                  fontSize: 12,
                                ),
                              ),
                              const Icon(
                                Icons.expand_more_rounded,
                                size: 16,
                                color: _quoteBlue,
                                semanticLabel: '展开引用',
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (layers == 0)
                  IconButton(
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 40,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(
                      Icons.close_rounded,
                      size: 16,
                      color: _muted,
                    ),
                    tooltip: '移除引用 1',
                    onPressed: onRemove == null ? null : () => onRemove!(first),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class SentQuotePlaceholder extends StatelessWidget {
  const SentQuotePlaceholder({
    super.key,
    required this.number,
    required this.text,
    required this.onTap,
    this.onLongPress,
  });

  final int number;
  final String text;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: _radius,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.format_quote_rounded,
                color: _quoteBlue,
                size: 15,
              ),
              const SizedBox(width: 4),
              Text(
                '引用 $number',
                style: const TextStyle(
                  color: _quoteBlue,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  _preview(text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _quoteBlue, fontSize: 12),
                ),
              ),
              const SizedBox(width: 3),
              const Icon(
                Icons.chevron_right_rounded,
                color: _quoteBlue,
                size: 14,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

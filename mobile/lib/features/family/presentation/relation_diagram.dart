import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../api/client.g.dart';

class RelationDiagram extends StatelessWidget {
  const RelationDiagram({
    super.key,
    required this.graph,
    required this.viewerRef,
    required this.tile,
  });
  final RelationMap graph;
  final String viewerRef;
  final Widget Function(RelationMember) tile;

  @override
  Widget build(BuildContext context) {
    List<RelationMember> row(String kind, List<String> order) {
      int rank(RelationMember person) {
        for (var i = 0; i < order.length; i++) {
          if (graph.links.any(
            (link) => link.target == person.memberRef && link.kind == order[i],
          )) {
            return i;
          }
        }
        return order.length;
      }

      final members = graph.members
          .where((person) => person.kind == kind)
          .toList();
      members.sort((a, b) => rank(a).compareTo(rank(b)));
      return members;
    }

    final elders = row('elder', const [
      'maternal_grandmother',
      'maternal_grandfather',
      'paternal_grandfather',
      'paternal_grandmother',
    ]);
    final parents = row('adult', const ['mother', 'father']);
    final children = row('child', const []);
    final family = <(String, String)>{};
    final ancestry = <(String, String)>{};
    final grandparents = <(String, String)>{};
    var throughParents = true;
    for (final link in graph.links) {
      if (link.kind == 'partner') continue;
      if (link.kind == 'mother' || link.kind == 'father') {
        family.add((link.target, link.source));
      } else {
        grandparents.add((link.target, link.source));
        final role = link.kind.startsWith('maternal_') ? 'mother' : 'father';
        final side = graph.links.where(
          (p) => p.source == link.source && p.kind == role,
        );
        if (side.length == 1) {
          ancestry.add((link.target, side.single.target));
        } else {
          // 这一侧家长尚未确认，直接连到已确认的孩子，避免把伴侣画成家长。
          throughParents = false;
        }
      }
    }
    final paired = graph.links.any((link) => link.kind == 'partner');
    return LayoutBuilder(
      builder: (context, constraints) {
        final count = math.max(
          elders.length,
          math.max(children.length, parents.length),
        );
        final minWidth = MediaQuery.textScalerOf(context).scale(16) * 3 + 24;
        final width = math.max(constraints.maxWidth, count * minWidth);
        Widget generation(List<RelationMember> members) {
          return IntrinsicHeight(
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (members == parents && paired)
                  FractionallySizedBox(
                    widthFactor: 0.5,
                    child: Container(height: 2, color: const Color(0xFF83A390)),
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final person in members)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: members.length > 2 ? 4 : 10,
                          ),
                          child: tile(person),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        }

        Widget connect(
          List<RelationMember> upper,
          List<RelationMember> lower,
          Set<(String, String)> links,
        ) {
          double x(List<RelationMember> row, String ref) =>
              (row.indexWhere((m) => m.memberRef == ref) + 0.5) / row.length;
          return CustomPaint(
            size: Size(width, 36),
            painter: _Branches([
              for (final (a, b) in links)
                (x(upper, a), x(lower, b), a == viewerRef || b == viewerRef),
            ]),
          );
        }

        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            child: Column(
              children: [
                if (elders.isNotEmpty) ...[
                  generation(elders),
                  connect(
                    elders,
                    throughParents ? parents : children,
                    throughParents ? ancestry : grandparents,
                  ),
                ],
                if (!throughParents) ...[
                  generation(children),
                  connect(children, parents, {
                    for (final (a, b) in family) (b, a),
                  }),
                ],
                generation(parents),
                if (throughParents && children.isNotEmpty) ...[
                  connect(parents, children, family),
                  generation(children),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _Branches extends CustomPainter {
  const _Branches(this.edges);
  final List<(double, double, bool)> edges;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (final (a, b, highlight) in edges) {
      final left = a * size.width, right = b * size.width;
      final half = size.height / 2;
      pen
        ..strokeWidth = highlight ? 2.5 : 1.6
        ..color = highlight ? const Color(0xFF226747) : const Color(0xFF83A390);
      canvas.drawPath(
        Path()
          ..moveTo(left, 0)
          ..cubicTo(left, half, right, half, right, size.height),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_Branches old) => old.edges != edges;
}

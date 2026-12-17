import 'package:flint_dart/ui.dart';

class DashboardPageTopbar extends StatelessComponent {
  DashboardPageTopbar({
    required this.title,
    required this.subtitle,
    this.actions,
  });

  final String title;
  final String subtitle;
  final Object? actions;

  @override
  View build() {
    return Container(
      dartStyle: _style,
      children: [
        Column(
          dartStyle: const DartStyle(gap: 4),
          children: [
            Text.h1(
              title,
              dartStyle: const DartStyle(
                margin: EdgeInsets.all(0),
                fontSize: 24,
                fontWeight: 800,
              ),
            ),
            if (subtitle.isNotEmpty)
              Text.p(
                subtitle,
                dartStyle: const DartStyle(
                  margin: EdgeInsets.all(0),
                  color: '#64748b',
                  fontSize: 14,
                ),
              ),
          ],
        ),
        if (actions != null)
          Container(
            dartStyle: const DartStyle(
              display: Display.flex,
              alignItems: AlignItems.center,
              gap: 10,
            ),
            child: actions,
          ),
      ],
    );
  }
}

const _style = DartStyle(
  display: Display.flex,
  alignItems: AlignItems.center,
  justifyContent: JustifyContent.between,
  margin: EdgeInsets.only(bottom: 24),
);

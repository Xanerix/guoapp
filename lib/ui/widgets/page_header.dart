import 'package:flutter/material.dart';

import '../app_scope.dart';

class PageHeader extends StatelessWidget {
  const PageHeader({super.key, required this.title, this.actions = const []});
  static const phoneHeight = 68.0;
  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: AppScope.formFactorOf(context) == FormFactor.phone ? 16 : 32,
    ),
    child: SizedBox(
      height: AppScope.formFactorOf(context) == FormFactor.phone
          ? phoneHeight
          : 80,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.headlineMedium,
              ),
            ),
          ),
          ...actions,
        ],
      ),
    ),
  );
}

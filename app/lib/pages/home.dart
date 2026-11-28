import 'package:flutter/material.dart';

import '../app_state.dart';
import '../appearance.dart';
import '../switching.dart';
import 'models.dart';
import 'settings.dart';
import 'status.dart';

/// 底部三个页签的外壳。
///
/// 页面按需构建（没点过的页签不发起网络请求），切换后保活。
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.app,
    required this.appearance,
    required this.switching,
  });

  final AppState app;
  final AppearanceController appearance;
  final SwitchingState switching;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  final Set<int> _visited = <int>{0};

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    if (!app.ready) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    final pages = <Widget>[
      StatusPage(
        app: app,
        switching: widget.switching,
        active: _index == 0,
      ),
      ModelsPage(
        app: app,
        switching: widget.switching,
        active: _index == 1,
      ),
      SettingsPage(app: app, appearance: widget.appearance),
    ];

    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: <Widget>[
          for (var i = 0; i < pages.length; i++)
            _visited.contains(i) ? pages[i] : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) {
          setState(() {
            _index = index;
            _visited.add(index);
          });
        },
        backgroundColor: scheme.surfaceContainer,
        indicatorColor: scheme.secondaryContainer,
        height: 72,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: const <NavigationDestination>[
          NavigationDestination(
            icon: Icon(Icons.monitor_heart_outlined),
            selectedIcon: Icon(Icons.monitor_heart),
            label: '状态',
          ),
          NavigationDestination(
            icon: Icon(Icons.memory_outlined),
            selectedIcon: Icon(Icons.memory),
            label: '模型',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}

import 'package:antgrid/design/app_toast.dart';
import 'package:flutter/widgets.dart';

/// A `MaterialApp.builder` mounting the [AppToastHost] that `main.dart` mounts
/// around the Navigator. Without one in the tree every toast is a silent
/// no-op, so a test that asserts on a toast needs this.
Widget appToastHostBuilder(BuildContext context, Widget? child) =>
    AppToastHost(child: child!);

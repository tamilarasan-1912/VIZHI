import 'package:flutter/material.dart';
import '../core/theme.dart';
import '../features/home/home_screen.dart';

class VizhiApp extends StatelessWidget {
  final bool autoGreet;

  const VizhiApp({super.key, this.autoGreet = true});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'VIZHI',
      debugShowCheckedModeBanner: false,
      theme: buildVizhiTheme(),
      home: HomeScreen(autoGreet: autoGreet),
    );
  }
}

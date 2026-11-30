// Which platform the app runs on, without dart:io (so the same code also builds for the web).
import 'package:flutter/foundation.dart';

bool get isWeb => kIsWeb;
bool get isWindows => !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
bool get isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

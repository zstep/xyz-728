import 'package:flutter/material.dart';

void showPengbaoBrief(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
}

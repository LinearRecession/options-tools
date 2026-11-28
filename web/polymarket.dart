import 'dart:js_interop';

import 'package:options_tools/screener/gateway.dart';

@JS()
// Defined in polymarket.js
external void jsPolymarketMain();

void main() {
  setupPolymarketJsInterop();
  jsPolymarketMain();
}

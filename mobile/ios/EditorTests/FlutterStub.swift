import Foundation

public protocol FlutterBinaryMessenger: NSObjectProtocol {}

public typealias FlutterResult = (Any?) -> Void

public class FlutterMethodCall: NSObject {
  public let method = ""
  public let arguments: Any? = nil
}

public class FlutterError: NSObject {
  public init(code: String, message: String?, details: Any?) {}
}

public class FlutterMethodChannel: NSObject {
  public init(name: String, binaryMessenger: FlutterBinaryMessenger) {}
  public func setMethodCallHandler(_ handler: ((FlutterMethodCall, @escaping FlutterResult) -> Void)?) {}
}

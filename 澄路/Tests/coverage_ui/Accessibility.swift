import AppKit
import Foundation
@MainActor struct AccessibleNode {
    let object:NSObject
    func attribute(_ name:String)->Any? {
        let getters=["AXIdentifier":"accessibilityIdentifier","AXTitle":"accessibilityTitle","AXDescription":"accessibilityLabel","AXValue":"accessibilityValue","AXRole":"accessibilityRole","AXChildren":"accessibilityChildren"]
        if let getter=getters[name] {
            let modern=NSSelectorFromString(getter)
            if object.responds(to:modern),let value=object.perform(modern)?.takeUnretainedValue(){return value}
        }
        let selector=NSSelectorFromString("accessibilityAttributeValue:")
        guard object.responds(to:selector) else{return nil}
        return object.perform(selector,with:name)?.takeUnretainedValue()
    }
    func accessibilityIdentifier()->String? {attribute("AXIdentifier") as? String}
    func accessibilityLabel()->String? {(attribute("AXTitle") as? String) ?? (attribute("AXDescription") as? String)}
    func accessibilityValue()->Any? {attribute("AXValue")}
    func booleanMethod(_ name:String)->Bool? {
        let selector=NSSelectorFromString(name)
        guard object.responds(to:selector),let implementation=object.method(for:selector) else{return nil}
        typealias Method = @convention(c) (AnyObject,Selector)->Bool
        return unsafeBitCast(implementation,to:Method.self)(object,selector)
    }
    func isAccessibilityEnabled()->Bool {booleanMethod("isAccessibilityEnabled") ?? (attribute("AXEnabled") as? NSNumber)?.boolValue ?? false}
    func accessibilityPerformPress()->Bool {
        if let result=booleanMethod("accessibilityPerformPress"){return result}
        let selector=NSSelectorFromString("accessibilityPerformAction:")
        guard object.responds(to:selector) else{return false}
        _ = object.perform(selector,with:"AXPress");return true
    }
}


#if os(macOS)
import SwiftUI

/// Drop-in for `@State` that builds with the Command Line Tools alone.
///
/// In the current SDK `@State` is a macro whose plugin (SwiftUIMacros) only ships with Xcode.
/// This wrapper stores a plain `State<Value>`; SwiftUI discovers it as a nested
/// `DynamicProperty`, so view-local state behaves exactly like `@State`.
@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private let storage: State<Value>

    init(wrappedValue: Value) {
        storage = State(initialValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> { storage.projectedValue }
}
#endif

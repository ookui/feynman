import SwiftUI

struct RelationGraphFonts: DynamicProperty {
    static let sizes = 9...24
    private static let defaults = (parent: 14, parentWrapped: 13, child: 12, childWrapped: 11)

    @AppStorage("relationGraph.parentSize") var parent = defaults.parent
    @AppStorage("relationGraph.parentWrappedSize") var parentWrapped = defaults.parentWrapped
    @AppStorage("relationGraph.childSize") var child = defaults.child
    @AppStorage("relationGraph.childWrappedSize") var childWrapped = defaults.childWrapped

    func restoreDefaults() {
        parent = Self.defaults.parent
        parentWrapped = Self.defaults.parentWrapped
        child = Self.defaults.child
        childWrapped = Self.defaults.childWrapped
    }
}

struct RelationGraphFontSettings: View {
    private var fonts = RelationGraphFonts()

    var body: some View {
        Section("Relationship Graph Font Sizes") {
            sizePicker("Parent Node", value: standardSize(fonts.$parent, wrapped: fonts.$parentWrapped))
            sizePicker("Parent Node · Long Title", value: fonts.$parentWrapped, maximum: fonts.parent)
            sizePicker("Child Node", value: standardSize(fonts.$child, wrapped: fonts.$childWrapped))
            sizePicker("Child Node · Long Title", value: fonts.$childWrapped, maximum: fonts.child)
            Button("Restore Default Font Sizes") { fonts.restoreDefaults() }
        }
    }

    private func standardSize(_ value: Binding<Int>, wrapped: Binding<Int>) -> Binding<Int> {
        Binding(get: { value.wrappedValue }, set: { size in
            value.wrappedValue = size
            wrapped.wrappedValue = min(wrapped.wrappedValue, size)
        })
    }

    private func sizePicker(_ label: LocalizedStringKey, value: Binding<Int>,
                            maximum: Int = RelationGraphFonts.sizes.upperBound) -> some View {
        Picker(label, selection: value) {
            ForEach(RelationGraphFonts.sizes.filter { $0 <= maximum }, id: \.self) { size in
                Text("\(size) pt").tag(size)
            }
        }.pickerStyle(.menu)
    }
}

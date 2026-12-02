#if os(iOS)
import SwiftUI

struct PhoneToast: Identifiable {
    let id = UUID()
    let title: String
    var message: String?
    var clipID: String?
    var action: Action?

    struct Action {
        let title: LocalizedStringKey
        let destructive: Bool
        let perform: () -> Void
    }
}

extension View {
    func phoneToasts(_ model: Model) -> some View {
        modifier(PhoneToastOverlay(model: model))
    }
}

private struct PhoneToastOverlay: ViewModifier {
    @ObservedObject var model: Model

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            if let toast = model.phoneToast {
                PhoneToastView(model: model, toast: toast)
                    .id(toast.id)
                    .padding(.horizontal, 16)
                    .padding(.top, 52)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.16), value: model.phoneToast?.id)
    }
}

private struct PhoneToastView: View {
    let model: Model
    let toast: PhoneToast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let action = toast.action {
                Text(verbatim: toast.title).font(.subheadline.weight(.semibold))
                if let message = toast.message {
                    Text(verbatim: message).font(.footnote).textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { model.dismissPhoneToast(toast) }
                        .accessibilityIdentifier("phone.toast.cancel")
                    Button(action.title, role: action.destructive ? .destructive : nil) {
                        model.dismissPhoneToast(toast)
                        action.perform()
                    }.accessibilityIdentifier("phone.toast.confirm")
                }.buttonStyle(.bordered)
            } else {
                Button { model.copyPhoneToast(toast) } label: {
                    HStack(spacing: 12) {
                        Text(verbatim: toast.title)
                            .font(.subheadline.weight(.medium)).lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Copy")
                .accessibilityIdentifier("phone.toast.copy")
            }
        }
        .padding(14)
        .frame(maxWidth: 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(.quaternary)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.11), radius: 10, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone.toast")
    }
}
#endif

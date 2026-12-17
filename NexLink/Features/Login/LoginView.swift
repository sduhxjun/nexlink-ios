import SwiftUI

/// 登录页（M0 骨架：UI 与安卓 login/LoginScreen.kt 对齐；M1 接真实接口）。
/// 布局基线：登录页底 #F2F0E9、白卡、品牌色主按钮（对齐安卓规范 §7 屏 1）。
struct LoginView: View {
    let session: Session

    @State private var phone = ""
    @State private var password = ""
    @State private var loading = false
    @State private var errorText: String?

    var body: some View {
        ZStack {
            NexColors.loginBg.ignoresSafeArea()
            VStack(spacing: 0) {
                Spacer()
                VStack(spacing: 18) {
                    Text("NexLink")
                        .font(NexType.h1.font)
                        .foregroundColor(NexColors.text)
                    Text("企业即时通讯")
                        .font(NexType.caption.font)
                        .foregroundColor(NexColors.sub)

                    TextField("手机号", text: $phone)
                        .keyboardType(.phonePad)
                        .padding(14)
                        .background(NexColors.card)
                        .cornerRadius(NexShape.field)

                    SecureField("密码", text: $password)
                        .textContentType(.password)
                        .padding(14)
                        .background(NexColors.card)
                        .cornerRadius(NexShape.field)

                    if let errorText = session.loginError ?? errorText {
                        Text(errorText)
                            .font(NexType.micro.font)
                            .foregroundColor(NexColors.danger)
                    }

                    Button {
                        signIn()
                    } label: {
                        Group {
                            if loading {
                                ProgressView().tint(NexColors.onBrand)
                            } else {
                                Text("登录").font(NexType.body.font)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(isInputValid ? NexColors.brand : NexColors.disabled)
                        .foregroundColor(NexColors.onBrand)
                        .cornerRadius(NexShape.button)
                    }
                    .disabled(!isInputValid || loading)
                }
                .padding(24)
                .background(NexColors.card)
                .cornerRadius(NexShape.card)
                .padding(.horizontal, 28)
                Spacer()
                Spacer()
            }
        }
    }

    private var isInputValid: Bool {
        phone.count >= 5 && password.count >= 4
    }

    private func signIn() {
        loading = true
        errorText = nil
        Task { @MainActor in
            // M1：signIn 内部映射 ApiError 文案（00012 密码错误等，与安卓同口径）
            await session.signIn(phone: phone, password: password)
            loading = false
        }
    }
}

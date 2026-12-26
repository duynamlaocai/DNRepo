import SwiftUI
import WebKit

struct ContentView: View {
    @StateObject private var viewModel = ChatWebViewModel()
    @State private var showToolbar = true
    @State private var showClearAlert = false

    private let bgColor = Color(red: 0x21 / 255.0, green: 0x21 / 255.0, blue: 0x21 / 255.0)

    var body: some View {
        ZStack(alignment: .top) {
            bgColor.ignoresSafeArea()

            VStack(spacing: 0) {
                if showToolbar {
                    HStack(spacing: 14) {
                        Button(action: viewModel.goBack) {
                            Image(systemName: "chevron.left")
                                .opacity(viewModel.canGoBack ? 1 : 0.35)
                        }
                        .disabled(!viewModel.canGoBack)

                        Button(action: viewModel.goForward) {
                            Image(systemName: "chevron.right")
                                .opacity(viewModel.canGoForward ? 1 : 0.35)
                        }
                        .disabled(!viewModel.canGoForward)

                        Button(action: viewModel.goHome) {
                            Image(systemName: "house")
                        }

                        Spacer()

                        Text("ChatGPT")
                            .font(.footnote.weight(.semibold))
                            .foregroundColor(.white.opacity(0.85))

                        Spacer()

                        Button(action: viewModel.openSileoRepo) {
                            Image(systemName: "shippingbox")
                        }
                        .accessibilityLabel("Open Sileo Repo")

                        Button(action: viewModel.reload) {
                            Image(systemName: "arrow.clockwise")
                        }

                        Menu {
                            Button("Hide Top Bar") { showToolbar = false }
                            Button("Open DNRepo in Sileo") { viewModel.openSileoRepo() }
                            Button("Clear Session & Reload", role: .destructive) {
                                showClearAlert = true
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(bgColor)
                }

                if viewModel.isLoading && viewModel.estimatedProgress < 1.0 {
                    ProgressView(value: viewModel.estimatedProgress)
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0x10 / 255.0, green: 0xA3 / 255.0, blue: 0x7F / 255.0))
                        .frame(height: 2)
                }

                ZStack {
                    ChatWebView(viewModel: viewModel)

                    if let error = viewModel.errorMessage {
                        VStack(spacing: 12) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 36))
                                .foregroundColor(.gray)
                            Text("Connection Error")
                                .font(.headline)
                                .foregroundColor(.white)
                            Text(error)
                                .font(.caption)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Button("Retry") {
                                viewModel.reload()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(red: 0x10 / 255.0, green: 0xA3 / 255.0, blue: 0x7F / 255.0))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(bgColor.opacity(0.95))
                    }
                }
            }

            if !showToolbar {
                HStack {
                    Spacer()
                    Button {
                        showToolbar = true
                    } label: {
                        Image(systemName: "chevron.down.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.white.opacity(0.45))
                            .padding(8)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { viewModel.popupWebView != nil },
            set: { if !$0 { viewModel.popupWebView = nil } }
        )) {
            if let popup = viewModel.popupWebView {
                NavigationView {
                    PopupWebViewSheet(webView: popup)
                        .navigationTitle("Sign In")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") {
                                    viewModel.popupWebView = nil
                                }
                            }
                        }
                }
            }
        }
        .alert("Clear ChatGPT session?", isPresented: $showClearAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                viewModel.clearCacheAndReload()
            }
        } message: {
            Text("This will sign you out and clear cached web data.")
        }
    }
}

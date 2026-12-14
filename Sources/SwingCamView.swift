#if os(iOS)
import SwiftUI
import AVFoundation
import AVKit

/// 스윙 캠 화면 — 아이폰을 거치해 두고 녹화를 켜면, 워치가 스윙을 감지할 때마다
/// 그 순간의 클립(앞 3초 + 뒤 2초)만 자동으로 저장된다.
struct SwingCamView: View {
    @ObservedObject private var cam = SwingCamController.shared
    @State private var playURL: URL?
    @State private var clips: [URL] = []

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                CameraPreview(session: cam.recorder.session)
                    .ignoresSafeArea(edges: .horizontal)
                if !cam.statusText.isEmpty {
                    Text(cam.statusText)
                        .font(.footnote)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.bottom, 12)
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 24) {
                // 수동 저장 (워치가 놓친 샷, 또는 워치 없이 테스트)
                Button {
                    cam.saveManualClip()
                } label: {
                    Label("지금 저장", systemImage: "square.and.arrow.down")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .disabled(!cam.isRecording)

                // 녹화 시작/종료
                Button {
                    cam.isRecording ? cam.stopSession() : cam.startSession()
                } label: {
                    ZStack {
                        Circle().stroke(.white.opacity(0.8), lineWidth: 4).frame(width: 68, height: 68)
                        if cam.isRecording {
                            RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30)
                        } else {
                            Circle().fill(.red).frame(width: 56, height: 56)
                        }
                    }
                }

                // 최근 클립 재생
                Button {
                    if let u = cam.lastClipURL ?? clips.first { playURL = u }
                } label: {
                    Label("클립 \(clipBadge)", systemImage: "play.rectangle")
                        .font(.footnote)
                }
                .buttonStyle(.bordered)
                .disabled(cam.lastClipURL == nil && clips.isEmpty)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(.black)
            .foregroundStyle(.white)
        }
        .background(.black)
        .navigationTitle("스윙 캠")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear { clips = ClipStore.allClips() }
        .onDisappear { cam.stopSession() }
        .onChange(of: cam.clipCount) { _ in clips = ClipStore.allClips() }
        .sheet(item: $playURL) { url in
            ClipPlayerSheet(url: url)
        }
    }

    private var clipBadge: String {
        cam.isRecording ? "\(cam.clipCount)" : "\(clips.count)"
    }
}

extension URL: Identifiable {
    public var id: String { absoluteString }
}

/// 클립 재생 시트 — 보관 토글 포함.
/// 보관 표시가 없는 클립은 30일 뒤 앱 실행 시 자동 삭제된다.
struct ClipPlayerSheet: View {
    let url: URL
    @State private var kept = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(kept ? "보관됨 — 계속 유지" : "보관하지 않으면 30일 후 삭제")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    kept.toggle()
                    ClipStore.setKept(url, kept)
                } label: {
                    Label(kept ? "보관됨" : "보관", systemImage: kept ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.borderedProminent)
                .tint(kept ? .green : .blue)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            VideoPlayer(player: AVPlayer(url: url))
        }
        .onAppear { kept = ClipStore.isKept(url) }
    }
}

/// AVCaptureSession 미리보기 레이어 래퍼.
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
#endif

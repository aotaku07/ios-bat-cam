import SwiftUI
import AVFoundation
import UIKit
import CoreMotion
import Accelerate

struct ContentView: View {
    @StateObject private var camera = Camera240Manager()
    @StateObject private var chirpDetector = ChirpAudioDetector()
    
    // 設定の永続化 (PC区別撤廃: 最大3台まで対等に登録可能)
    @AppStorage("controllerIP") private var controllerIP: String = "192.168.0.112" // PC IP 1
    @AppStorage("analysisIP") private var analysisIP: String = "192.168.0.126"     // PC IP 2 (126解析PCを初期登録)
    @AppStorage("thirdIP") private var thirdIP: String = ""                        // PC IP 3
    @AppStorage("uploadIp1") private var uploadIp1: Bool = true                    // PC IP 1 へ動画送信するか
    @AppStorage("uploadIp2") private var uploadIp2: Bool = true                    // PC IP 2 へ動画送信するか
    @AppStorage("uploadIp3") private var uploadIp3: Bool = true                    // PC IP 3 へ動画送信するか
    @AppStorage("cameraRole") private var cameraRole: String = "cam_front_right"   // "cam_front_right", "cam_back_right", "cam_front_left", "cam_back_left", "cam_rear"
    @AppStorage("remoteEnabled") private var remoteEnabled: Bool = true
    @AppStorage("shutterSpeedDenominator") private var shutterSpeedDenominator: Double = 0 // 0 = Auto, 1000...2000 = Manual (1/x sec)
    @AppStorage("aspectRatioMode") private var aspectRatioMode: String = "16:9"    // "9:16", "16:9", "4:3", "1:1"
    @AppStorage("chirpDetectionEnabled") private var chirpDetectionEnabled: Bool = false
    @AppStorage("chirpThreshold") private var chirpThreshold: Double = 0.18        // デフォルト0.35から0.18へ引き下げ（遠距離・騒音対応）
    @AppStorage("cameraPowerMode_v28") private var cameraPowerMode: String = "manual_on" // デフォルトで常時ONにして起動直後からカメラ映像を確実に表示
    @AppStorage("uiHidden") private var uiHidden: Bool = false                     // UI非表示状態の永続化
    @AppStorage("savedZoomFactor") private var savedZoomFactor: Double = 1.0       // ズーム倍率の永続化
    @AppStorage("default_126_added_v1") private var default126Added: Bool = false

    @State private var showSettings: Bool = false
    @State private var baseZoom: CGFloat = 1.0

    private func flushSettingsToDisk() {
        let ud = UserDefaults.standard
        ud.set(controllerIP, forKey: "controllerIP")
        ud.set(analysisIP, forKey: "analysisIP")
        ud.set(thirdIP, forKey: "thirdIP")
        ud.set(uploadIp1, forKey: "uploadIp1")
        ud.set(uploadIp2, forKey: "uploadIp2")
        ud.set(uploadIp3, forKey: "uploadIp3")
        ud.set(cameraRole, forKey: "cameraRole")
        ud.set(remoteEnabled, forKey: "remoteEnabled")
        ud.set(shutterSpeedDenominator, forKey: "shutterSpeedDenominator")
        ud.set(aspectRatioMode, forKey: "aspectRatioMode")
        ud.set(chirpDetectionEnabled, forKey: "chirpDetectionEnabled")
        ud.set(chirpThreshold, forKey: "chirpThreshold")
        ud.set(cameraPowerMode, forKey: "cameraPowerMode_v28")
        ud.set(uiHidden, forKey: "uiHidden")
        ud.set(savedZoomFactor, forKey: "savedZoomFactor")
        ud.set(true, forKey: "default_126_added_v1")
        ud.synchronize()
    }

    private func roleDisplayName(_ role: String) -> String {
        switch role {
        case "cam_front_right": return "↗️ 右前カメラ (Front-Right)"
        case "cam_back_right": return "↘️ 右後カメラ (Back-Right)"
        case "cam_front_left": return "↖️ 左前カメラ (Front-Left)"
        case "cam_back_left": return "↙️ 左後カメラ (Back-Left)"
        case "cam_rear": return "🔙 後ろカメラ (Rear)"
        default: return "↗️ 右前カメラ (Front-Right)"
        }
    }

    var body: some View {
        ZStack {
            // カメラプレビュー & ピンチズームジェスチャー (常時裏で保持し、破棄・再生成による黒画面を防止)
            CameraPreview(session: camera.session)
                .ignoresSafeArea()
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let target = baseZoom * value
                            camera.setZoom(factor: target)
                        }
                        .onEnded { _ in
                            baseZoom = camera.currentZoomFactor
                            savedZoomFactor = Double(camera.currentZoomFactor)
                            flushSettingsToDisk()
                        }
                )

            if !camera.isCameraRunning {
                // カメラ省電力スリープ表示（キオスクのready待機時）
                ZStack {
                    Color.black.ignoresSafeArea()
                    VStack(spacing: 14) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 54))
                            .foregroundColor(.gray)
                        Text("💤 カメラ待機中 (省電力モード)")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundColor(.white)
                        if cameraPowerMode == "auto" {
                            Text("キオスクがプレビュー画面（Ready）に遷移すると\n自動でカメラが起動します\n（すぐ映すには下の「🎥 常時ON」を押してください）")
                                .font(.system(size: 13))
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                        } else {
                            Text("カメラは強制OFFモードに設定されています")
                                .font(.system(size: 13))
                                .foregroundColor(.red.opacity(0.8))
                        }
                    }
                    .padding()
                }
            }
            
            // 録画中の極太赤枠（三脚や遠くからでも一目で分かる）
            if camera.isRecording {
                Rectangle()
                    .stroke(Color.red, lineWidth: 10)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // 撮影画角・比率調整マスク (9:16縦長 / 16:9横長 / 4:3 / 1:1)
            if aspectRatioMode != "9:16" {
                GeometryReader { geo in
                    let screenW = geo.size.width
                    let screenH = geo.size.height
                    // 縦持ち時の中央クロップマスク高さを計算
                    let targetRatioH: CGFloat = {
                        if aspectRatioMode == "16:9" {
                            // 16:9 横長スリット (幅 = screenW, 高さ = screenW * 9 / 16)
                            return screenW * 9.0 / 16.0
                        } else if aspectRatioMode == "4:3" {
                            // 4:3 スリット (幅 = screenW, 高さ = screenW * 3 / 4)
                            return screenW * 3.0 / 4.0
                        } else if aspectRatioMode == "1:1" {
                            // 1:1 正方形スリット (幅 = screenW, 高さ = screenW)
                            return screenW
                        }
                        return screenH
                    }()
                    let maskH = max(0, (screenH - targetRatioH) / 2.0)

                    VStack(spacing: 0) {
                        ZStack(alignment: .bottom) {
                            Color.black.opacity(0.65)
                            Rectangle().fill(Color.yellow.opacity(0.9)).frame(height: 1.5)
                        }
                        .frame(height: maskH)
                        
                        Spacer()
                        
                        ZStack(alignment: .top) {
                            Color.black.opacity(0.65)
                            Rectangle().fill(Color.yellow.opacity(0.9)).frame(height: 1.5)
                        }
                        .frame(height: maskH)
                    }
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                }
            }



            if !uiHidden {
            VStack {
                // ─────────────────────────────────────────────
                // 上部ステータスHUD (超特大で視認性抜群)
                // ─────────────────────────────────────────────
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(camera.isRecording ? Color.red : (camera.isUploading ? Color.yellow : Color.green))
                            .frame(width: 18, height: 18)
                        
                        if camera.isRecording {
                            if camera.isAutoCountingDown {
                                Text("🔴 REC 録画中 (残り \(camera.remainingSeconds)秒)")
                                    .font(.system(size: 18, weight: .black))
                                    .foregroundColor(.red)
                            } else {
                                Text("🔴 REC 録画中...")
                                    .font(.system(size: 18, weight: .black))
                                    .foregroundColor(.red)
                            }
                        } else if camera.isUploading {
                            Text("⏳ 解析PCへ送信中...")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundColor(.yellow)
                        } else {
                            Text("🟢 待機中 (PCからの合図待ち)")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.green)
                        }
                        
                        Spacer()
                        
                        // バージョンバッジ (v2.36)
                        Text("v2.36")
                            .font(.system(size: 11, weight: .heavy))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.yellow)
                            .foregroundColor(.black)
                            .cornerRadius(4)
                        
                        Button(action: { showSettings.toggle() }) {
                            Image(systemName: "gearshape.fill")
                                .foregroundColor(.white)
                                .font(.system(size: 16))
                                .padding(8)
                                .background(Color.black.opacity(0.6))
                                .clipShape(Circle())
                        }
                    }
                    
                    // サブ情報バー
                    HStack {
                        Text("役割: \(roleDisplayName(cameraRole))")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)

                        
                        Spacer()
                        
                        Text(camera.statusMessage)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .padding(12)
                .background(Color.black.opacity(0.85))
                .cornerRadius(12)
                .frame(maxWidth: 600)
                .padding(.horizontal)
                .padding(.top, 4)

                // ─────────────────────────────────────────────
                // チャープ音検出コントロールバー (ON/OFF & 検出回数表示)
                // ─────────────────────────────────────────────
                HStack(spacing: 8) {
                    // ON/OFF 切り替えボタン
                    Button(action: {
                        chirpDetectionEnabled.toggle()
                        chirpDetector.detectionThreshold = Float(chirpThreshold)
                        if chirpDetectionEnabled {
                            chirpDetector.startDetection()
                        } else {
                            chirpDetector.stopDetection()
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: chirpDetectionEnabled ? "mic.fill" : "mic.slash.fill")
                                .font(.system(size: 12, weight: .bold))
                            Text(chirpDetectionEnabled ? "🔊 ON" : "🔇 OFF")
                                .font(.system(size: 11, weight: .heavy))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(chirpDetectionEnabled ? Color.green : Color.gray.opacity(0.5))
                        .foregroundColor(chirpDetectionEnabled ? .black : .white)
                        .cornerRadius(7)
                    }

                    // 検出回数バッジ (オン〜オフまでの累計回数)
                    HStack(spacing: 4) {
                        Text("検出:")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.8))
                        Text("\(chirpDetector.chirpCount)回")
                            .font(.system(size: 13, weight: .black))
                            .foregroundColor(chirpDetector.chirpCount > 0 ? .yellow : .white)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6))
                    .cornerRadius(7)

                    // ★ ピークスコア & 閾値表示（現場での音圧確認用）
                    HStack(spacing: 3) {
                        Text("閾値:\(String(format: "%.2f", chirpThreshold))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.cyan)
                        Text("(Peak:\(String(format: "%.2f", chirpDetector.lastPeakCorrelation)))")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundColor(chirpDetector.lastPeakCorrelation >= Float(chirpThreshold) ? .yellow : .gray)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6))
                    .cornerRadius(7)

                    // カウントクリアボタン
                    if chirpDetector.chirpCount > 0 {
                        Button(action: {
                            chirpDetector.resetCount()
                        }) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white.opacity(0.8))
                                .padding(5)
                                .background(Color.white.opacity(0.2))
                                .clipShape(Circle())
                        }
                    }

                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.80))
                .cornerRadius(10)
                .frame(maxWidth: 600)
                .padding(.horizontal)
                .padding(.top, 2)

                // ─────────────────────────────────────────────
                // ★ チャープ音検出時の特大ポップアップバナー
                // ─────────────────────────────────────────────
                if chirpDetector.isRecentlyDetected {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.fill")
                            .foregroundColor(.yellow)
                            .font(.system(size: 26))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("⚡ チャープ同期音 (2kHz-5kHz) を検出！ (スコア: \(String(format: "%.2f", chirpDetector.lastPeakCorrelation)))")
                                .font(.system(size: 15, weight: .black))
                                .foregroundColor(.yellow)
                            Text("今回セッション累計: \(chirpDetector.chirpCount) 回検出")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.92))
                    .cornerRadius(12)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.yellow, lineWidth: 2)
                    )
                    .shadow(color: .yellow.opacity(0.6), radius: 10)
                    .padding(.top, 6)
                    .transition(.scale.combined(with: .opacity))
                }

                Spacer()

                // ─────────────────────────────────────────────
                // 手動ズームコントロール & 映像向き回転コントロール
                // ─────────────────────────────────────────────
                VStack(spacing: 6) {
                    // ズームバー
                    HStack(spacing: 12) {
                        Text("🔍 ズーム:")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                        
                        ForEach(camera.isUltraWideSupported ? [0.5, 1.0, 1.5, 2.0, 3.0] : [1.0, 1.5, 2.0, 3.0], id: \.self) { z in
                            Button(action: {
                                baseZoom = CGFloat(z)
                                camera.setZoom(factor: CGFloat(z))
                            }) {
                                Text(String(format: "%.1fx", z))
                                    .font(.system(size: 13, weight: .heavy))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(abs(camera.currentZoomFactor - CGFloat(z)) < 0.1 ? Color.yellow : Color.black.opacity(0.6))
                                    .foregroundColor(abs(camera.currentZoomFactor - CGFloat(z)) < 0.1 ? Color.black : Color.white)
                                    .cornerRadius(8)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                    )
                            }
                        }
                    }

                    // 撮影画角・比率バー (9:16縦型 / 16:9横型 / 4:3標準 / 1:1正方形)
                    HStack(spacing: 8) {
                        Text("📐 縦横比:")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                        
                        ForEach(["9:16", "16:9", "4:3", "1:1"], id: \.self) { ratio in
                            Button(action: {
                                aspectRatioMode = ratio
                            }) {
                                Text(ratio == "9:16" ? "9:16 (縦全身)" : (ratio == "16:9" ? "16:9 (横ワイド)" : (ratio == "4:3" ? "4:3" : "1:1")))
                                    .font(.system(size: 11, weight: .heavy))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 4)
                                    .background(aspectRatioMode == ratio ? Color.cyan : Color.black.opacity(0.6))
                                    .foregroundColor(aspectRatioMode == ratio ? Color.black : Color.white)
                                    .cornerRadius(8)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                    )
                            }
                        }
                    }

                    Divider().background(Color.white.opacity(0.2))

                    // ─────────────────────────────────────────────
                    // シャッタースピード設定 (1/1000 〜 1/2000秒 マニュアル調整 & オート)
                    // ─────────────────────────────────────────────
                    VStack(spacing: 6) {
                        HStack(spacing: 8) {
                            Text("⚡ シャッター:")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                            
                            Text(shutterSpeedDenominator <= 0 ? "自動 (Auto)" : "1/\(Int(shutterSpeedDenominator))秒")
                                .font(.system(size: 11, weight: .heavy))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(shutterSpeedDenominator <= 0 ? Color.green.opacity(0.25) : Color.yellow.opacity(0.25))
                                .foregroundColor(shutterSpeedDenominator <= 0 ? .green : .yellow)
                                .cornerRadius(6)
                            
                            Spacer()
                            
                            // Auto 復帰ボタン
                            Button(action: {
                                shutterSpeedDenominator = 0
                                camera.setShutterSpeed(denominator: 0)
                            }) {
                                Text("Auto")
                                    .font(.system(size: 11, weight: .heavy))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(shutterSpeedDenominator <= 0 ? Color.green : Color.black.opacity(0.6))
                                    .foregroundColor(shutterSpeedDenominator <= 0 ? .black : .white)
                                    .cornerRadius(6)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                    )
                            }
                            
                            // プリセットボタン (1/1000, 1/1500, 1/2000)
                            ForEach([1000.0, 1500.0, 2000.0], id: \.self) { speed in
                                Button(action: {
                                    shutterSpeedDenominator = speed
                                    camera.setShutterSpeed(denominator: speed)
                                }) {
                                    Text("1/\(Int(speed))")
                                        .font(.system(size: 11, weight: .heavy))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                        .background(abs(shutterSpeedDenominator - speed) < 1.0 ? Color.yellow : Color.black.opacity(0.6))
                                        .foregroundColor(abs(shutterSpeedDenominator - speed) < 1.0 ? .black : .white)
                                        .cornerRadius(6)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .stroke(Color.white.opacity(0.3), lineWidth: 1)
                                        )
                                }
                            }
                        }
                        
                        // 1000〜2000 のマニュアル微調整スライダー (50単位でステップ調整)
                        if shutterSpeedDenominator > 0 {
                            HStack(spacing: 8) {
                                Text("1/1000s")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.7))
                                
                                Slider(
                                    value: Binding(
                                        get: { shutterSpeedDenominator },
                                        set: { newVal in
                                            let snapped = round(newVal / 50.0) * 50.0
                                            shutterSpeedDenominator = snapped
                                            camera.setShutterSpeed(denominator: snapped)
                                        }
                                    ),
                                    in: 1000...2000,
                                    step: 50
                                )
                                .accentColor(.yellow)
                                
                                Text("1/2000s")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.7))
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 16)
                .background(Color.black.opacity(0.75))
                .cornerRadius(20)
                .frame(maxWidth: 600)
                .padding(.bottom, 6)

                // ─────────────────────────────────────────────
                // 下部コントロールパネル
                // ─────────────────────────────────────────────
                VStack(spacing: 12) {
                    // ─────────────────────────────────────────────
                    // カメラ電源モード切替 (自動キオスク連動 / 強制ON / 強制OFF)
                    // ─────────────────────────────────────────────
                    HStack(spacing: 6) {
                        Text("📷 電源:")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)

                        Button(action: {
                            cameraPowerMode = "auto"
                            camera.setPowerMode("auto")
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.badge.automatic.fill")
                                Text("自動 (連動)")
                            }
                            .font(.system(size: 11, weight: .heavy))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(cameraPowerMode == "auto" ? Color.green : Color.white.opacity(0.15))
                            .foregroundColor(cameraPowerMode == "auto" ? .black : .white)
                            .cornerRadius(7)
                        }

                        Button(action: {
                            cameraPowerMode = "manual_on"
                            camera.setPowerMode("manual_on")
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "video.fill")
                                Text("常時ON")
                            }
                            .font(.system(size: 11, weight: .heavy))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(cameraPowerMode == "manual_on" ? Color.orange : Color.white.opacity(0.15))
                            .foregroundColor(cameraPowerMode == "manual_on" ? .black : .white)
                            .cornerRadius(7)
                        }

                        Button(action: {
                            cameraPowerMode = "manual_off"
                            camera.setPowerMode("manual_off")
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "video.slash.fill")
                                Text("常時OFF")
                            }
                            .font(.system(size: 11, weight: .heavy))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(cameraPowerMode == "manual_off" ? Color.red : Color.white.opacity(0.15))
                            .foregroundColor(cameraPowerMode == "manual_off" ? .white : .white)
                            .cornerRadius(7)
                        }
                    }

                    // カメラ役割切り替え (右前 / 右後 / 左前 / 左後 / 後ろ)
                    HStack(spacing: 4) {
                        ForEach([
                            ("cam_front_right", "↗️ 右前"),
                            ("cam_back_right", "↘️ 右後"),
                            ("cam_front_left", "↖️ 左前"),
                            ("cam_back_left", "↙️ 左後"),
                            ("cam_rear", "🔙 後ろ")
                        ], id: \.0) { roleId, label in
                            Button(action: {
                                cameraRole = roleId
                                restartListening()
                            }) {
                                Text(label)
                                    .font(.system(size: 11, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(cameraRole == roleId ? Color.purple : Color.white.opacity(0.15))
                                    .foregroundColor(.white)
                                    .cornerRadius(8)
                            }
                        }
                    }

                    // 設定詳細アコーディオン
                    if showSettings {
                        VStack(spacing: 8) {
                            HStack {
                                Text("PC IP 1:")
                                    .font(.caption)
                                    .foregroundColor(.white)
                                    .frame(width: 72, alignment: .leading)
                                TextField("例: 192.168.0.112", text: $controllerIP)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .font(.caption)
                            }

                            HStack {
                                Text("PC IP 2:")
                                    .font(.caption)
                                    .foregroundColor(.white)
                                    .frame(width: 72, alignment: .leading)
                                TextField("2台目PC (任意)", text: $analysisIP)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .font(.caption)
                            }

                            HStack {
                                Text("PC IP 3:")
                                    .font(.caption)
                                    .foregroundColor(.white)
                                    .frame(width: 72, alignment: .leading)
                                TextField("3台目PC (任意)", text: $thirdIP)
                                    .textFieldStyle(RoundedBorderTextFieldStyle())
                                    .font(.caption)
                            }

                            HStack(spacing: 6) {
                                Text("チャープ感度:")
                                    .font(.caption)
                                    .foregroundColor(.white)
                                    .frame(width: 85, alignment: .leading)
                                
                                ForEach([0.15, 0.18, 0.22, 0.28, 0.35], id: \.self) { th in
                                    Button(action: {
                                        chirpThreshold = th
                                        chirpDetector.detectionThreshold = Float(th)
                                    }) {
                                        Text(String(format: "%.2f", th))
                                            .font(.system(size: 10, weight: .heavy))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 3)
                                            .background(abs(chirpThreshold - th) < 0.01 ? Color.yellow : Color.black.opacity(0.6))
                                            .foregroundColor(abs(chirpThreshold - th) < 0.01 ? .black : .white)
                                            .cornerRadius(5)
                                    }
                                }
                            }

                            Toggle(isOn: $remoteEnabled) {
                                Text("PC遠隔トリガーを受信 (常時スタンバイ)")
                                    .font(.caption)
                                    .foregroundColor(.white)
                            }
                            .onChange(of: remoteEnabled) { _ in
                                restartListening()
                            }
                        }
                        .padding(10)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(8)
                    }

                    // 手動録画ボタン
                    Button(action: {
                        if camera.isRecording {
                            camera.stopRecordingAndUpload(
                                controllerIP: controllerIP,
                                analysisIP: analysisIP,
                                cameraRole: cameraRole
                            )
                        } else {
                            camera.startRecording(
                                autoDuration: 0,
                                controllerIP: controllerIP,
                                analysisIP: analysisIP,
                                cameraRole: cameraRole
                            )
                        }
                    }) {
                        HStack {
                            Image(systemName: camera.isRecording ? "stop.circle.fill" : "record.circle")
                            Text(camera.isRecording ? "⏹ 録画停止 & 解析PCへ送信" : "🔴 手動 240fps 録画スタート")
                        }
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(camera.isRecording ? Color.red : Color.blue)
                        .cornerRadius(12)
                    }
                }
                .padding()
                .frame(maxWidth: 600)
                .background(Color.black.opacity(0.85))
                .cornerRadius(14)
                .padding(.bottom, 8)
            }
            } // end if !uiHidden

            // UI表示/非表示 切り替えフローティングボタン (右上常駐)
            VStack {
                HStack {
                    Spacer()
                    Button(action: {
                        uiHidden.toggle()
                        flushSettingsToDisk()
                    }) {
                        Text(uiHidden ? "👁 UI表示" : "👁 UI隠す")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.65))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.cyan.opacity(0.7), lineWidth: 1))
                            .cornerRadius(8)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 8)
                }
                Spacer()
            }
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            UIDevice.current.isBatteryMonitoringEnabled = true

            // 廃止済み役割(正面/右側面/左側面)が残っていたら右前へ移行
            if cameraRole == "cam_front" || cameraRole == "cam_side_right" || cameraRole == "cam_side_left" {
                cameraRole = "cam_front_right"
            }
            // 既存端末で PC IP 2 が未設定なら 126PC を一度だけ自動追加
            if !default126Added {
                if analysisIP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && controllerIP.trimmingCharacters(in: .whitespacesAndNewlines) != "192.168.0.126"
                    && thirdIP.trimmingCharacters(in: .whitespacesAndNewlines) != "192.168.0.126" {
                    analysisIP = "192.168.0.126"
                }
                default126Added = true
            }
            flushSettingsToDisk()

            camera.onRemoteSettingsReceived = { [weak camera] s in
                var needRestart = false
                if let nr = s["camera_role"] as? String,
                   ["cam_front_right", "cam_back_right", "cam_front_left", "cam_back_left", "cam_rear"].contains(nr) {
                    if nr != cameraRole {
                        cameraRole = nr
                        needRestart = true
                    }
                }
                if let pm = s["power_mode"] as? String, ["auto", "manual_on", "manual_off"].contains(pm) {
                    cameraPowerMode = pm
                    camera?.setPowerMode(pm)
                }
                if let uih = s["ui_hidden"] as? Bool {
                    uiHidden = uih
                }
                if let z = s["zoom"] as? Double, z >= 0.5, z <= 5.0 {
                    savedZoomFactor = z
                    baseZoom = CGFloat(z)
                    camera?.setZoom(factor: CGFloat(z))
                } else if let zn = s["zoom"] as? NSNumber {
                    let z = zn.doubleValue
                    if z >= 0.5 && z <= 5.0 {
                        savedZoomFactor = z
                        baseZoom = CGFloat(z)
                        camera?.setZoom(factor: CGFloat(z))
                    }
                }
                if let sh = s["shutter_denom"] as? NSNumber {
                    let v = max(0.0, sh.doubleValue)
                    shutterSpeedDenominator = v
                    camera?.setShutterSpeed(denominator: v)
                }
                if let ratio = s["aspect_ratio"] as? String, ["9:16", "16:9", "4:3", "1:1"].contains(ratio) {
                    aspectRatioMode = ratio
                }
                if let ce = s["chirp_enabled"] as? Bool {
                    chirpDetectionEnabled = ce
                    if ce {
                        chirpDetector.detectionThreshold = Float(chirpThreshold)
                        chirpDetector.startDetection()
                    } else {
                        chirpDetector.stopDetection()
                    }
                }
                if let cth = s["chirp_threshold"] as? NSNumber {
                    let v = cth.doubleValue
                    if v >= 0.05 && v <= 0.9 {
                        chirpThreshold = v
                        chirpDetector.detectionThreshold = Float(v)
                    }
                }
                if let ip1 = s["controller_ip"] as? String {
                    let t = ip1.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t != controllerIP { controllerIP = t; needRestart = true }
                }
                if let ip2 = s["analysis_ip"] as? String {
                    let t = ip2.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t != analysisIP { analysisIP = t; needRestart = true }
                }
                if let ip3 = s["third_ip"] as? String {
                    let t = ip3.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t != thirdIP { thirdIP = t; needRestart = true }
                }
                if let u1 = s["upload_ip1"] as? Bool { uploadIp1 = u1 }
                if let u2 = s["upload_ip2"] as? Bool { uploadIp2 = u2 }
                if let u3 = s["upload_ip3"] as? Bool { uploadIp3 = u3 }
                flushSettingsToDisk()
                if needRestart {
                    restartListening()
                }
            }

            camera.startGravityOrientationTracker()
            camera.setPowerMode(cameraPowerMode)
            camera.setup240fpsCamera()
            if savedZoomFactor >= 0.5 && savedZoomFactor <= 5.0 {
                baseZoom = CGFloat(savedZoomFactor)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    camera.setZoom(factor: CGFloat(savedZoomFactor))
                }
            }
            if shutterSpeedDenominator > 0 {
                camera.setShutterSpeed(denominator: shutterSpeedDenominator)
            }
            chirpDetector.detectionThreshold = Float(chirpThreshold)
            if chirpDetectionEnabled {
                chirpDetector.startDetection()
            }
            restartListening()
        }
        .onChange(of: cameraRole) { _ in flushSettingsToDisk() }
        .onChange(of: cameraPowerMode) { _ in flushSettingsToDisk() }
        .onChange(of: controllerIP) { _ in flushSettingsToDisk() }
        .onChange(of: analysisIP) { _ in flushSettingsToDisk() }
        .onChange(of: thirdIP) { _ in flushSettingsToDisk() }
        .onChange(of: aspectRatioMode) { _ in flushSettingsToDisk() }
        .onChange(of: shutterSpeedDenominator) { _ in flushSettingsToDisk() }
        .onChange(of: chirpDetectionEnabled) { _ in flushSettingsToDisk() }
        .onChange(of: chirpThreshold) { _ in flushSettingsToDisk() }
        .onChange(of: remoteEnabled) { _ in flushSettingsToDisk() }
        .onChange(of: uiHidden) { _ in flushSettingsToDisk() }
        .onDisappear {
            camera.stopGravityOrientationTracker()
            chirpDetector.stopDetection()
        }
    }

    private func restartListening() {
        if remoteEnabled {
            camera.startListening(
                controllerIP: controllerIP,
                analysisIP: analysisIP,
                thirdIP: thirdIP,
                cameraRole: cameraRole
            )
        } else {
            camera.stopListening()
        }
    }
}

// ─────────────────────────────────────────────
// 240fps カメラマネージャー & 遠隔同期 (最大3台のPC対等連携)
// ─────────────────────────────────────────────
class Camera240Manager: NSObject, ObservableObject, AVCaptureFileOutputRecordingDelegate, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var saved240Format: AVCaptureDevice.Format?
    private var saved240FPS: Int = 240
    private var isCapturingCalibPhoto: Bool = false
    private let previewQueue = DispatchQueue(label: "com.amsp.previewQueue")
    private var lastPreviewSentTime: TimeInterval = 0
    private var isSendingPreview: Bool = false
    private var currentRotationAngle: Int = 90
    
    private var currentControllerIP: String = ""
    private var currentAnalysisIP: String = ""
    private var currentThirdIP: String = ""
    private var currentCameraRole: String = "cam_front_right"
    
    private var isListening: Bool = false
    private var listeningTasks: [String: URLSessionDataTask] = [:]
    private var countdownTimer: Timer?
    var onRemoteSettingsReceived: (([String: Any]) -> Void)?
    
    @Published var isRecording = false
    private var isTestModeRecording = false
    private var isShareRecordingMode = false
    private var shareSessionId: String = ""
    private var shareSlot: String = "front"
    private var chunkDurationSec: Double = 0
    private var chunkPlanSeconds: [Double] = []
    private var recordingStartedAt: Date? = nil
    private var chunkPhaseLockedT0: Double? = nil
    private var chunkSessionId: String = ""
    private var chunkAnalysisMode: String = "both"
    private var chunkStepParam: String = ""
    private var currentChunkIndex: Int = 0
    private var isRollingChunk: Bool = false
    private var chunkRollTimer: Timer?
    private let chunkUploadQueue = DispatchQueue(label: "com.amsp.batcam.chunkUpload", qos: .userInitiated)
    private lazy var chunkUploadSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.httpMaximumConnectionsPerHost = 2
        cfg.timeoutIntervalForRequest = 180
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()
    @Published var isUploading = false
    @Published var isAutoCountingDown = false
    @Published var remainingSeconds = 0
    @Published var currentZoomFactor: CGFloat = 1.0
    @Published var isUltraWideSupported: Bool = (AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil)
    @Published var isUsingUltraWide: Bool = false
    private var activeVideoDevice: AVCaptureDevice?
    private var activeVideoInput: AVCaptureDeviceInput?
    @Published var currentShutterDenominator: Double = 0
    @Published var currentISO: Float = 0
    @Published var statusMessage = "待機中 (240fps スタンバイ)"
    
    private let sessionQueue = DispatchQueue(label: "com.amsp.sessionQueue", qos: .userInitiated)
    private var isSessionConfigured: Bool = false

    // カメラ電源ライフサイクル管理
    @Published var isCameraRunning = true
    @Published var isKioskReadyOrRecording = false
    @Published var kioskScreenState = "standby"
    private var powerMode: String = "manual_on" // "auto", "manual_on", "manual_off"

    func setPowerMode(_ mode: String) {
        self.powerMode = mode
        applyCameraPowerState()
    }

    func applyCameraPowerState() {
        switch powerMode {
        case "manual_on":
            startCameraSessionIfNeeded()
        case "manual_off":
            if !isRecording {
                stopCameraSessionIfNeeded()
            }
        default: // "auto" (キオスクがreadyまたはrecording中ならカメラON、それ以外はOFF)
            if isKioskReadyOrRecording || isRecording {
                startCameraSessionIfNeeded()
            } else {
                stopCameraSessionIfNeeded()
            }
        }
    }

    func startCameraSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.isSessionConfigured else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async {
                self.isCameraRunning = self.session.isRunning
                self.updateMovieOrientation()
                print("[CameraPower] ✅ カメラセッション起動 (ON: \(self.session.isRunning))")
            }
        }
    }

    func stopCameraSessionIfNeeded() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async {
                self.isCameraRunning = false
                print("[CameraPower] 💤 カメラセッション停止 (OFF / 省電力モード)")
            }
        }
    }

    func setRotation(angle: Int) {
        currentRotationAngle = angle
        updateMovieOrientation()
    }
    
    func updateMovieOrientation() {
        guard let connection = movieOutput.connection(with: .video) else { return }
        if connection.isVideoOrientationSupported {
            switch currentRotationAngle {
            case 90: connection.videoOrientation = .portrait
            case 180: connection.videoOrientation = .landscapeLeft
            case 270: connection.videoOrientation = .portraitUpsideDown
            default: connection.videoOrientation = .landscapeRight
            }
        }
    }
    
    private func applyLockedHighFPS(to device: AVCaptureDevice) {
        guard let fmt = self.saved240Format else { return }
        do {
            try device.lockForConfiguration()
            if device.activeFormat != fmt {
                device.activeFormat = fmt
            }
            if device.automaticallyAdjustsVideoHDREnabled {
                device.automaticallyAdjustsVideoHDREnabled = false
            }
            if device.isVideoHDREnabled {
                device.isVideoHDREnabled = false
            }
            if device.isLowLightBoostSupported {
                device.automaticallyEnablesLowLightBoostWhenAvailable = false
            }
            let frameDuration = CMTime(value: 1, timescale: Int32(self.saved240FPS))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            // オート露出時の最低シャッタースピードを 1/500秒 にハードウェア制限 (ブラー軽減＋30fps落ち防止、明るい時は自動でさらに高速化)
            let minExp = device.activeFormat.minExposureDuration
            let maxExp = device.activeFormat.maxExposureDuration
            let minAutoShutterFloor = CMTime(value: 1, timescale: 500)
            let targetAutoMaxExp = min(frameDuration, minAutoShutterFloor)
            let clampedMaxExp = max(minExp, min(targetAutoMaxExp, maxExp))
            device.activeMaxExposureDuration = clampedMaxExp

            // マニュアルシャッター指定時はフォーマット/FPSロック直後に必ず再適用 (iOSの自動オート復帰を防止)
            if self.desiredShutterDenominator > 0, device.isExposureModeSupported(.custom) {
                let clampedDenom = max(500.0, min(self.desiredShutterDenominator, 4000.0))
                let targetDuration = CMTime(value: 1, timescale: Int32(clampedDenom))
                let safeDuration = max(minExp, min(targetDuration, maxExp))
                let minISO = device.activeFormat.minISO
                let maxISO = device.activeFormat.maxISO
                let curISO = device.iso > 0 ? device.iso : 400.0
                let targetISO = min(maxISO, max(minISO, curISO))
                device.setExposureModeCustom(duration: safeDuration, iso: targetISO) { [weak self] _ in
                    DispatchQueue.main.async {
                        self?.currentISO = targetISO
                        self?.currentShutterDenominator = clampedDenom
                    }
                }
            }
            device.unlockForConfiguration()
        } catch {
            print("[HighFPS] lockForConfiguration error:", error)
        }
        if let conn = self.movieOutput.connection(with: .video) {
            if conn.isVideoStabilizationSupported {
                conn.preferredVideoStabilizationMode = .off
            }
            conn.isEnabled = true
        }
    }

    func setup240fpsCamera() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self = self else { return }
            guard granted else {
                DispatchQueue.main.async {
                    self.statusMessage = "❌ カメラ権限が拒否されています (設定で許可してください)"
                    self.isCameraRunning = false
                }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                guard let self = self else { return }
                self.configure240fpsSession()
            }
        }
    }

    private func currentVideoDevice() -> AVCaptureDevice? {
        if let dev = self.activeVideoDevice {
            return dev
        }
        if self.isUsingUltraWide,
           let uw = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) {
            return uw
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    private func selectBestHighFPSFormat(for device: AVCaptureDevice) -> (AVCaptureDevice.Format?, Int) {
        var targetFPS: Int = 30
        var bestFormat: AVCaptureDevice.Format?
        let preferredSubtypes: [FourCharCode] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        // 8-bit SDR (420v / 420f) の 720p (1280x720) 240fps を最優先選択（Wi-Fi帯域＆デコード負荷最適化）
        for desiredFPS in [240, 120, 60] {
            for prefer720p in [true, false] {
                for require8Bit in [true, false] {
                    for format in device.formats {
                        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                        if prefer720p {
                            guard dims.width == 1280 && dims.height == 720 else { continue }
                        } else {
                            guard dims.width >= 1280 && dims.width <= 1920 else { continue }
                        }
                        let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                        if require8Bit && !preferredSubtypes.contains(subtype) { continue }
                        for range in format.videoSupportedFrameRateRanges {
                            if range.maxFrameRate >= Double(desiredFPS) {
                                bestFormat = format
                                targetFPS = desiredFPS
                                break
                            }
                        }
                        if bestFormat != nil { break }
                    }
                    if bestFormat != nil { break }
                }
                if bestFormat != nil { break }
            }
            if bestFormat != nil { break }
        }
        return (bestFormat, targetFPS)
    }

    // 共有動画録画用: 1080p (1920x1080) 60fps 8-bit SDR フォーマットを適用
    private func applyShare1080p60FPS(to device: AVCaptureDevice) {
        let preferredSubtypes: [FourCharCode] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        var bestFmt: AVCaptureDevice.Format?
        for prefer1080p in [true, false] {
            for require8Bit in [true, false] {
                for fmt in device.formats {
                    let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                    if prefer1080p {
                        guard dims.width == 1920 && dims.height == 1080 else { continue }
                    } else {
                        guard dims.width >= 1280 && dims.width <= 1920 else { continue }
                    }
                    let subtype = CMFormatDescriptionGetMediaSubType(fmt.formatDescription)
                    if require8Bit && !preferredSubtypes.contains(subtype) { continue }
                    if fmt.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 60.0 }) {
                        bestFmt = fmt
                        break
                    }
                }
                if bestFmt != nil { break }
            }
            if bestFmt != nil { break }
        }
        guard let fmt = bestFmt else {
            applyLockedHighFPS(to: device)
            return
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = fmt
            let frameDur = CMTime(value: 1, timescale: 60)
            device.activeVideoMinFrameDuration = frameDur
            device.activeVideoMaxFrameDuration = frameDur
            let hwZoom: CGFloat = self.isUsingUltraWide ? 1.0 : max(1.0, min(self.currentZoomFactor, device.activeFormat.videoMaxZoomFactor))
            device.videoZoomFactor = hwZoom
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch {
            print("[Share 1080p60] Format config error: \(error)")
        }
    }

    private func configure240fpsSession() {
            self.sessionQueue.async {
                if !self.isSessionConfigured {
                    self.session.beginConfiguration()
                    self.session.sessionPreset = .inputPriority
                    guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                          let input = try? AVCaptureDeviceInput(device: device) else {
                        self.session.commitConfiguration()
                        DispatchQueue.main.async {
                            self.statusMessage = "カメラ初期化エラー"
                        }
                        return
                    }
                    
                    if self.session.canAddInput(input) {
                        self.session.addInput(input)
                        self.activeVideoDevice = device
                        self.activeVideoInput = input
                    }
                    // チャープ音同期用にマイク音声入力もセッションへ接続 (240fps映像と同時に音声トラックを録音)
                    if let audioDevice = AVCaptureDevice.default(for: .audio),
                       let audioInput = try? AVCaptureDeviceInput(device: audioDevice),
                       self.session.canAddInput(audioInput) {
                        self.session.addInput(audioInput)
                        print("[CameraAudio] ✅ マイク入力を録画セッションへ接続しました（チャープ音録音有効）")
                    } else {
                        print("[CameraAudio] ⚠️ マイク入力の追加をスキップしました（権限またはデバイス未許可）")
                    }
                    if self.session.canAddOutput(self.movieOutput) { self.session.addOutput(self.movieOutput) }
                    if self.session.canAddOutput(self.videoDataOutput) {
                        self.videoDataOutput.alwaysDiscardsLateVideoFrames = true
                        self.videoDataOutput.setSampleBufferDelegate(self, queue: self.previewQueue)
                        self.session.addOutput(self.videoDataOutput)
                    }
                    // ※ photoOutput は常時接続すると240fpsが30fpsへ制限されるため、キャリブ静止画撮影時のみ一時追加する
                    
                    let (bestFormat, targetFPS) = self.selectBestHighFPSFormat(for: device)
                    
                    self.session.commitConfiguration()

                    var msg = "✅ 標準カメラで起動 (PC待機中)"
                    if let format = bestFormat {
                        self.saved240Format = format
                        self.saved240FPS = targetFPS
                        self.applyLockedHighFPS(to: device)
                        let actualFPS = device.activeVideoMinFrameDuration.seconds > 0
                            ? Int(round(1.0 / device.activeVideoMinFrameDuration.seconds))
                            : targetFPS
                        msg = "✅ \(actualFPS)fps ロック成功 (PC待機中)"
                    }
                    
                    self.isSessionConfigured = true
                    DispatchQueue.main.async {
                        self.statusMessage = msg
                        self.updateMovieOrientation()
                    }
                }
                self.applyCameraPowerState()
            }
    }
    
    // ─────────────────────────────────────────────
    // ズーム設定 (iPhone 12 mini 等の 0.5x 超広角物理レンズ切替対応)
    // ─────────────────────────────────────────────
    private func switchCameraLens(useUltraWide: Bool, targetZoom: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            guard !self.isRecording && !self.isCapturingCalibPhoto else { return }
            let deviceType: AVCaptureDevice.DeviceType = useUltraWide ? .builtInUltraWideCamera : .builtInWideAngleCamera
            guard let newDevice = AVCaptureDevice.default(deviceType, for: .video, position: .back),
                  let newInput = try? AVCaptureDeviceInput(device: newDevice) else {
                return
            }

            self.session.beginConfiguration()
            self.session.sessionPreset = .inputPriority
            if let oldInput = self.activeVideoInput {
                self.session.removeInput(oldInput)
            }
            if self.session.canAddInput(newInput) {
                self.session.addInput(newInput)
                self.activeVideoDevice = newDevice
                self.activeVideoInput = newInput
            } else if let oldInput = self.activeVideoInput, self.session.canAddInput(oldInput) {
                self.session.addInput(oldInput)
                self.session.commitConfiguration()
                return
            }
            let (bestFormat, targetFPS) = self.selectBestHighFPSFormat(for: newDevice)
            self.session.commitConfiguration()

            if let format = bestFormat {
                self.saved240Format = format
                self.saved240FPS = targetFPS
                self.applyLockedHighFPS(to: newDevice)
            }
            var finalZoomDisplay: CGFloat = useUltraWide ? 0.5 : 1.0
            do {
                try newDevice.lockForConfiguration()
                if useUltraWide {
                    newDevice.videoZoomFactor = 1.0
                    finalZoomDisplay = 0.5
                } else {
                    let maxZoom = min(newDevice.activeFormat.videoMaxZoomFactor, 5.0)
                    let clamped = max(1.0, min(targetZoom, maxZoom))
                    newDevice.videoZoomFactor = clamped
                    finalZoomDisplay = clamped
                }
                newDevice.unlockForConfiguration()
            } catch {
                print("[CameraLens] Zoom apply error:", error)
            }

            let actualFPS = newDevice.activeVideoMinFrameDuration.seconds > 0
                ? Int(round(1.0 / newDevice.activeVideoMinFrameDuration.seconds))
                : targetFPS
            let msg = useUltraWide
                ? "✅ 超広角 0.5x (\(actualFPS)fps ロック) 準備完了"
                : "✅ 広角 1.0x (\(actualFPS)fps ロック) 準備完了"
            DispatchQueue.main.async {
                self.isUsingUltraWide = useUltraWide
                self.currentZoomFactor = finalZoomDisplay
                self.statusMessage = msg
                self.updateMovieOrientation()
            }
        }
    }

    func setZoom(factor: CGFloat) {
        if factor < 0.85 && self.isUltraWideSupported {
            if !self.isUsingUltraWide {
                switchCameraLens(useUltraWide: true, targetZoom: 0.5)
                return
            }
            guard let device = currentVideoDevice() else { return }
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = 1.0
                device.unlockForConfiguration()
                DispatchQueue.main.async {
                    self.currentZoomFactor = 0.5
                }
            } catch {
                print("UltraWide zoom error:", error)
            }
            return
        }

        if self.isUsingUltraWide {
            switchCameraLens(useUltraWide: false, targetZoom: max(1.0, factor))
            return
        }

        guard let device = currentVideoDevice() else { return }
        do {
            try device.lockForConfiguration()
            let maxZoom = min(device.activeFormat.videoMaxZoomFactor, 5.0)
            let clamped = max(1.0, min(factor, maxZoom))
            device.videoZoomFactor = clamped
            device.unlockForConfiguration()
            DispatchQueue.main.async {
                self.currentZoomFactor = clamped
            }
        } catch {
            print("Zoom error:", error)
        }
    }
    
    // ─────────────────────────────────────────────
    // シャッタースピード設定 (1/1000〜1/2000秒 マニュアル固定 & オート)
    // ─────────────────────────────────────────────
    private var desiredShutterDenominator: Double = 0

    func setShutterSpeed(denominator: Double) {
        self.desiredShutterDenominator = denominator
        guard let device = currentVideoDevice() else { return }
        do {
            try device.lockForConfiguration()
            if denominator <= 0 {
                // オート露出へ復帰（最低シャッタースピード 1/500秒 を維持）
                let minDuration = device.activeFormat.minExposureDuration
                let maxDuration = device.activeFormat.maxExposureDuration
                let floorDur = CMTime(value: 1, timescale: 500)
                device.activeMaxExposureDuration = max(minDuration, min(floorDur, maxDuration))
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                DispatchQueue.main.async {
                    self.currentShutterDenominator = 0
                }
                print("[Camera] Exposure mode restored to continuousAutoExposure (min shutter 1/500s)")
            } else {
                // マニュアル固定 (1/1000 〜 1/2000秒)
                let clampedDenom = max(500.0, min(denominator, 4000.0))
                let targetDuration = CMTime(value: 1, timescale: Int32(clampedDenom))
                let minDuration = device.activeFormat.minExposureDuration
                let maxDuration = device.activeFormat.maxExposureDuration
                let safeDuration = max(minDuration, min(targetDuration, maxDuration))
                
                let minISO = device.activeFormat.minISO
                let maxISO = device.activeFormat.maxISO
                // 高速シャッター時は受光量が激減するため、ISO感度を適切な範囲で確保
                let current = device.iso
                let targetISO = min(maxISO, max(minISO, max(current, 400.0)))
                
                if device.isExposureModeSupported(.custom) {
                    device.setExposureModeCustom(duration: safeDuration, iso: targetISO) { [weak self] _ in
                        guard let self = self else { return }
                        DispatchQueue.main.async {
                            self.currentISO = targetISO
                        }
                    }
                    DispatchQueue.main.async {
                        self.currentShutterDenominator = clampedDenom
                    }
                    print("[Camera] Custom shutter set: 1/\(Int(clampedDenom))s, ISO: \(targetISO)")
                }
            }
            device.unlockForConfiguration()
        } catch {
            print("Shutter speed configuration error:", error)
        }
    }
    
    // ─────────────────────────────────────────────
    // PC遠隔トリガー待機 (Long Polling - 最大3台対等並列待受)
    // ─────────────────────────────────────────────
    private func registeredPCIPs() -> [String] {
        var result: [String] = []
        for raw in [currentControllerIP, currentAnalysisIP, currentThirdIP] {
            let clean = sanitizeIP(raw)
            if !clean.isEmpty && !result.contains(clean) {
                result.append(clean)
            }
        }
        return result
    }

    private func peerIpsQueryParam() -> String {
        let ips = registeredPCIPs()
        guard !ips.isEmpty else { return "" }
        return "&peer_ips=" + ips.joined(separator: ",")
    }

    func startListening(controllerIP: String, analysisIP: String, thirdIP: String = "", cameraRole: String) {
        stopListening()
        self.currentControllerIP = controllerIP
        self.currentAnalysisIP = analysisIP
        self.currentThirdIP = thirdIP
        self.currentCameraRole = cameraRole
        let targets = registeredPCIPs()
        guard !targets.isEmpty else {
            DispatchQueue.main.async {
                self.statusMessage = "⚠️ PC IPを1つ以上登録してください"
            }
            return
        }
        self.isListening = true
        pollNextCommand()
    }
    
    func stopListening() {
        self.isListening = false
        for (_, task) in listeningTasks {
            task.cancel()
        }
        listeningTasks.removeAll()
    }

    private func pollNextCommand() {
        guard isListening else { return }
        for cleanIP in registeredPCIPs() {
            pollNextCommand(for: cleanIP)
        }
    }
    
    private func buildTelemetryQuery() -> String {
        let ud = UserDefaults.standard
        let lvl = UIDevice.current.batteryLevel
        let batPct = lvl >= 0 ? Int(round(lvl * 100.0)) : -1
        let st = UIDevice.current.batteryState
        let chg = (st == .charging || st == .full) ? 1 : 0
        let pm = ud.string(forKey: "cameraPowerMode_v28") ?? powerMode
        let uih = ud.bool(forKey: "uiHidden") ? 1 : 0
        let shutter = Int(round(ud.double(forKey: "shutterSpeedDenominator")))
        let ratio = ud.string(forKey: "aspectRatioMode") ?? "16:9"
        let chirp = ud.bool(forKey: "chirpDetectionEnabled") ? 1 : 0
        let chirpTh = String(format: "%.2f", ud.object(forKey: "chirpThreshold") != nil ? ud.double(forKey: "chirpThreshold") : 0.18)
        let rem = (ud.object(forKey: "remoteEnabled") != nil ? ud.bool(forKey: "remoteEnabled") : true) ? 1 : 0
        let ip1 = (ud.string(forKey: "controllerIP") ?? currentControllerIP).trimmingCharacters(in: .whitespacesAndNewlines)
        let ip2 = (ud.string(forKey: "analysisIP") ?? currentAnalysisIP).trimmingCharacters(in: .whitespacesAndNewlines)
        let ip3 = (ud.string(forKey: "thirdIP") ?? currentThirdIP).trimmingCharacters(in: .whitespacesAndNewlines)
        let u1 = (ud.object(forKey: "uploadIp1") != nil ? ud.bool(forKey: "uploadIp1") : true) ? 1 : 0
        let u2 = (ud.object(forKey: "uploadIp2") != nil ? ud.bool(forKey: "uploadIp2") : true) ? 1 : 0
        let u3 = (ud.object(forKey: "uploadIp3") != nil ? ud.bool(forKey: "uploadIp3") : true) ? 1 : 0
        let enc: (String) -> String = { s in
            s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        }
        var actShutter = 0
        var actIso = 0
        if let dev = currentVideoDevice() {
            let expSec = CMTimeGetSeconds(dev.exposureDuration)
            if expSec.isFinite && expSec > 1e-6 {
                actShutter = Int(round(1.0 / expSec))
            }
            if dev.iso.isFinite && dev.iso > 0 {
                actIso = Int(round(dev.iso))
            }
        }
        return "&os=ios&bat=\(batPct)&chg=\(chg)&pm=\(enc(pm))&uih=\(uih)&shutter=\(shutter)&act_shutter=\(actShutter)&act_iso=\(actIso)&ratio=\(enc(ratio))&chirp=\(chirp)&chirp_th=\(chirpTh)&rem=\(rem)&ip1=\(enc(ip1))&ip2=\(enc(ip2))&ip3=\(enc(ip3))&u1=\(u1)&u2=\(u2)&u3=\(u3)"
    }

    private func pollNextCommand(for cleanIP: String) {
        if let oldTask = listeningTasks[cleanIP] {
            oldTask.cancel()
            listeningTasks.removeValue(forKey: cleanIP)
        }
        guard isListening else { return }
        
        let zoomStr = String(format: "%.2f", Double(currentZoomFactor))
        let peerParam = peerIpsQueryParam()
        let teleParam = buildTelemetryQuery()
        guard let url = URL(string: "http://\(cleanIP):8080/api/wait_command?camera=\(currentCameraRole)&zoom=\(zoomStr)\(peerParam)\(teleParam)") else {
            return
        }
        
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        
        let task = URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self, self.isListening else { return }
            
            if let error = error as NSError?, error.code == NSURLErrorCancelled {
                return
            }
            
            if let data = data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let action = json["action"] as? String {
                
                // duration を安全にパース (NSNumber, Double, String どの型でも対応)
                var duration: Double = 0.0
                if let num = json["duration"] as? NSNumber {
                    duration = num.doubleValue
                } else if let d = json["duration"] as? Double {
                    duration = d
                } else if let s = json["duration"] as? String, let d = Double(s) {
                    duration = d
                }
                
                DispatchQueue.main.async {
                    // キオスク画面状態およびカメラ要求フラグの更新
                    if let req = json["camera_required"] as? Bool {
                        self.isKioskReadyOrRecording = req
                        self.applyCameraPowerState()
                    }
                    if let kScreen = json["kiosk_screen"] as? String {
                        self.kioskScreenState = kScreen
                    }

                    if action == "CAMERA_ON" {
                        self.isKioskReadyOrRecording = true
                        self.applyCameraPowerState()
                    } else if action == "CAMERA_OFF" {
                        if !self.isRecording {
                            self.isKioskReadyOrRecording = false
                            self.applyCameraPowerState()
                        }
                    } else if action == "START" {
                        self.isKioskReadyOrRecording = true
                        self.startCameraSessionIfNeeded()
                        if !self.isRecording {
                            self.isTestModeRecording = (json["test_mode"] as? Bool) ?? false
                            if let cs = json["chunk_sec"] as? Double {
                                self.chunkDurationSec = cs
                            } else if let csi = json["chunk_sec"] as? Int {
                                self.chunkDurationSec = Double(csi)
                            } else {
                                self.chunkDurationSec = 0
                            }
                            if let rawPlan = json["chunk_plan"] as? [NSNumber] {
                                self.chunkPlanSeconds = rawPlan.map { $0.doubleValue }.filter { $0 >= 3.0 }
                            } else if let rawPlanD = json["chunk_plan"] as? [Double] {
                                self.chunkPlanSeconds = rawPlanD.filter { $0 >= 3.0 }
                            } else {
                                self.chunkPlanSeconds = []
                            }
                            if !self.chunkPlanSeconds.isEmpty && self.chunkDurationSec < 5.0 {
                                self.chunkDurationSec = self.chunkPlanSeconds[0]
                            }
                            self.chunkPhaseLockedT0 = nil
                            self.chunkSessionId = (json["session_id"] as? String) ?? ""
                            self.chunkAnalysisMode = (json["analysis_mode"] as? String) ?? "both"
                            if let st = json["step"] as? Int {
                                self.chunkStepParam = "&step=\(st)"
                            } else {
                                self.chunkStepParam = ""
                            }
                            self.startRecording(
                                autoDuration: duration,
                                controllerIP: self.currentControllerIP,
                                analysisIP: self.currentAnalysisIP,
                                cameraRole: self.currentCameraRole
                            )
                        }
                    } else if action == "SET_CHUNK_PLAN" {
                        let sid = (json["session_id"] as? String) ?? ""
                        if self.isRecording && (sid.isEmpty || sid == self.chunkSessionId) {
                            var newPlan: [Double] = []
                            if let rawPlan = json["chunk_plan"] as? [NSNumber] {
                                newPlan = rawPlan.map { $0.doubleValue }.filter { $0 >= 3.0 }
                            } else if let rawPlanD = json["chunk_plan"] as? [Double] {
                                newPlan = rawPlanD.filter { $0 >= 3.0 }
                            }
                            if !newPlan.isEmpty {
                                self.chunkPlanSeconds = newPlan
                                let t0 = (json["t0_sec"] as? NSNumber)?.doubleValue ?? (json["t0_sec"] as? Double)
                                self.chunkPhaseLockedT0 = t0
                                let totalDur = (json["duration"] as? NSNumber)?.doubleValue ?? newPlan.reduce(0, +)
                                if let started = self.recordingStartedAt, self.isAutoCountingDown, totalDur > 0 {
                                    let elapsed = Date().timeIntervalSince(started)
                                    self.remainingSeconds = max(2, Int(ceil(totalDur - elapsed)))
                                }
                                self.scheduleNextChunkRollFromPlan()
                                if let t0Val = t0 {
                                    self.statusMessage = "🔴 240fps 録画中 (⚡位相ロック t0=\(String(format: "%.1f", t0Val))s)..."
                                }
                            }
                        }
                    } else if action == "STOP" {
                        if let tm = json["test_mode"] as? Bool {
                            self.isTestModeRecording = tm
                        }
                        if self.isRecording {
                            self.stopRecordingAndUpload(
                                controllerIP: self.currentControllerIP,
                                analysisIP: self.currentAnalysisIP,
                                cameraRole: self.currentCameraRole
                            )
                        }
                    } else if action == "MEASURE_TILT" {
                        self.measureAndSendTilt()
                    } else if action == "UPDATE_SETTINGS" {
                        if let sDict = json["settings"] as? [String: Any] {
                            self.onRemoteSettingsReceived?(sDict)
                        }
                    } else if action == "START_SHARE_RECORDING" {
                        self.isKioskReadyOrRecording = true
                        self.startCameraSessionIfNeeded()
                        if !self.isRecording {
                            self.isShareRecordingMode = true
                            self.isTestModeRecording = false
                            self.chunkDurationSec = 0
                            self.shareSessionId = (json["session_id"] as? String) ?? ""
                            self.shareSlot = (json["slot"] as? String) ?? (self.currentCameraRole.lowercased().contains("rear") ? "rear" : "front")
                            var shareDur: Double = 240.0
                            if let dn = json["duration_sec"] as? NSNumber {
                                shareDur = dn.doubleValue
                            } else if let dd = json["duration_sec"] as? Double {
                                shareDur = dd
                            } else if let di = json["duration_sec"] as? Int {
                                shareDur = Double(di)
                            }
                            self.startRecording(
                                autoDuration: shareDur,
                                controllerIP: self.currentControllerIP,
                                analysisIP: self.currentAnalysisIP,
                                cameraRole: self.currentCameraRole
                            )
                        }
                    } else if action == "STOP_SHARE_RECORDING" {
                        if self.isRecording {
                            self.stopRecordingAndUpload(
                                controllerIP: self.currentControllerIP,
                                analysisIP: self.currentAnalysisIP,
                                cameraRole: self.currentCameraRole
                            )
                        }
                    } else if action == "CAPTURE_CALIB_FRAME" {
                        self.isKioskReadyOrRecording = true
                        self.startCameraSessionIfNeeded()
                        DispatchQueue.main.asyncAfter(deadline: .now() + (self.isCameraRunning ? 0.15 : 1.0)) {
                            self.captureHighResCalibPhoto()
                        }
                    }
                }
            }
            
            // アップロード中以外の時は、すぐに次回のコマンド待ちを再開
            if !self.isUploading {
                let delay: Double = (error != nil) ? 1.5 : 0.2
                DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
                    self.pollNextCommand(for: cleanIP)
                }
            }
        }
        listeningTasks[cleanIP] = task
        task.resume()
    }
    
    // ─────────────────────────────────────────────
    // 録画の開始・停止 (カウントダウン自動停止付き)
    // ─────────────────────────────────────────────
    func startRecording(autoDuration: Double = 0, controllerIP: String = "", analysisIP: String = "", cameraRole: String = "") {
        guard !isRecording else { return }
        if !controllerIP.isEmpty { self.currentControllerIP = controllerIP }
        if !analysisIP.isEmpty { self.currentAnalysisIP = analysisIP }
        if !cameraRole.isEmpty { self.currentCameraRole = cameraRole }
        
        let useChunking = self.isTestModeRecording && self.chunkDurationSec >= 5.0
        self.currentChunkIndex = 0
        self.isRollingChunk = false
        let initialName = useChunking ? "swing_chunk_0.mp4" : "swing_240fps.mp4"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(initialName)
        try? FileManager.default.removeItem(at: tempURL)
        sessionQueue.async {
            // キャリブ用の photoOutput が残っていた場合のみ外す (videoDataOutput は付け外しするとセッション再構築で録画失敗するため常時維持)
            var needsReconfig = false
            if self.session.outputs.contains(self.photoOutput) || !self.session.outputs.contains(self.movieOutput) || self.session.sessionPreset != .inputPriority {
                needsReconfig = true
                self.session.beginConfiguration()
                if self.session.outputs.contains(self.photoOutput) {
                    self.session.removeOutput(self.photoOutput)
                }
                if !self.session.outputs.contains(self.movieOutput), self.session.canAddOutput(self.movieOutput) {
                    self.session.addOutput(self.movieOutput)
                }
                self.session.sessionPreset = .inputPriority
                self.session.commitConfiguration()
            }

            if !self.session.isRunning {
                self.session.startRunning()
                needsReconfig = true
            }
            if let device = self.currentVideoDevice() {
                if self.isShareRecordingMode {
                    self.applyShare1080p60FPS(to: device)
                } else {
                    self.applyLockedHighFPS(to: device)
                }
            }
            self.updateMovieOrientation()

            let beginRec = {
                guard self.isRecording else { return }
                // セッション再構成ゼロでプレビュー出力だけを一時停止し、ISP帯域を録画へ100%集中
                if let prevConn = self.videoDataOutput.connection(with: .video) {
                    prevConn.isEnabled = false
                }
                if let device = self.currentVideoDevice() {
                    if self.isShareRecordingMode {
                        self.applyShare1080p60FPS(to: device)
                    } else {
                        self.applyLockedHighFPS(to: device)
                    }
                }
                if !self.movieOutput.isRecording {
                    self.movieOutput.startRecording(to: tempURL, recordingDelegate: self)
                }
            }
            if needsReconfig {
                self.sessionQueue.asyncAfter(deadline: .now() + 0.15, execute: beginRec)
            } else {
                beginRec()
            }
        }
        
        isRecording = true
        if self.isShareRecordingMode {
            statusMessage = "🔴 共有動画 1080p 60fps 録画中..."
        } else if useChunking && !self.chunkPlanSeconds.isEmpty {
            statusMessage = "🔴 240fps 録画中 (⚡計画チャンク \(self.chunkPlanSeconds.count)分割)..."
        } else {
            statusMessage = useChunking ? "🔴 240fps 録画中 (⚡\(Int(chunkDurationSec))秒チャンク先行)..." : "🔴 240fps 録画中..."
        }
        self.recordingStartedAt = Date()
        
        // チャンク先行送信タイマー (chunk_plan 指定時は初球t0位相ロック対応の可変切替、未指定時は従来の固定周期)
        chunkRollTimer?.invalidate()
        chunkRollTimer = nil
        if useChunking {
            if !self.chunkPlanSeconds.isEmpty {
                self.scheduleNextChunkRollFromPlan()
            } else {
                let roleLow = self.currentCameraRole.lowercased()
                var firstDelay = self.chunkDurationSec
                if self.chunkDurationSec >= 25.0 {
                    if roleLow.contains("front") { firstDelay = max(10.0, self.chunkDurationSec - 10.0) }
                    else if roleLow.contains("rear") { firstDelay = self.chunkDurationSec + 10.0 }
                }
                let triggerRoll = { [weak self] in
                    guard let self = self, self.isRecording else { return }
                    // 端数チャンク防止: 自動停止まで残り10秒未満ならロールせず最終チャンクに含める
                    if self.isAutoCountingDown && self.remainingSeconds < 10 {
                        return
                    }
                    self.sessionQueue.async {
                        guard self.isRecording, self.movieOutput.isRecording, !self.isRollingChunk else { return }
                        self.isRollingChunk = true
                        self.movieOutput.stopRecording()
                    }
                }
                chunkRollTimer = Timer.scheduledTimer(withTimeInterval: firstDelay, repeats: false) { [weak self] _ in
                    guard let self = self, self.isRecording else { return }
                    triggerRoll()
                    self.chunkRollTimer = Timer.scheduledTimer(withTimeInterval: self.chunkDurationSec, repeats: true) { _ in
                        triggerRoll()
                    }
                }
            }
        }
        
        // 自動停止タイマー (画面カウントダウン表示 & 時間切れで確実停止)
        countdownTimer?.invalidate()
        if autoDuration > 0 {
            isAutoCountingDown = true
            remainingSeconds = Int(ceil(autoDuration))
            countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
                guard let self = self else { return }
                self.remainingSeconds -= 1
                if self.remainingSeconds <= 0 {
                    t.invalidate()
                    self.isAutoCountingDown = false
                    if self.isRecording {
                        print("[AutoStopTimer] Countdown finished. Stopping recording automatically...")
                        self.stopRecordingAndUpload(
                            controllerIP: self.currentControllerIP,
                            analysisIP: self.currentAnalysisIP,
                            cameraRole: self.currentCameraRole
                        )
                    }
                }
            }
        } else {
            isAutoCountingDown = false
        }
    }
    
    private func scheduleNextChunkRollFromPlan() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isRecording, !self.chunkPlanSeconds.isEmpty else { return }
            self.chunkRollTimer?.invalidate()
            self.chunkRollTimer = nil
            let idx = self.currentChunkIndex
            // 最終チャンクはロールせず、自動停止タイマーで終了して最終送信する
            guard idx < self.chunkPlanSeconds.count - 1 else { return }
            let targetElapsed = self.chunkPlanSeconds.prefix(idx + 1).reduce(0.0, +)
            let elapsed = Date().timeIntervalSince(self.recordingStartedAt ?? Date())
            let delay = max(0.5, targetElapsed - elapsed)
            self.chunkRollTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self = self, self.isRecording else { return }
                if self.isAutoCountingDown && self.remainingSeconds < 4 {
                    return
                }
                self.sessionQueue.async {
                    guard self.isRecording, self.movieOutput.isRecording, !self.isRollingChunk else { return }
                    self.isRollingChunk = true
                    self.movieOutput.stopRecording()
                }
            }
        }
    }

    func stopRecordingAndUpload(controllerIP: String, analysisIP: String, cameraRole: String) {
        guard isRecording || movieOutput.isRecording else { return }
        countdownTimer?.invalidate()
        chunkRollTimer?.invalidate()
        chunkRollTimer = nil
        isRollingChunk = false
        isAutoCountingDown = false
        
        self.currentControllerIP = controllerIP
        self.currentAnalysisIP = analysisIP
        self.currentCameraRole = cameraRole
        
        isRecording = false
        isUploading = true
        statusMessage = "⏳ 録画停止・解析PCへ送信中..."

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.movieOutput.isRecording {
                self.movieOutput.stopRecording()
            } else {
                if let prevConn = self.videoDataOutput.connection(with: .video) {
                    prevConn.isEnabled = true
                }
                DispatchQueue.main.async {
                    self.isUploading = false
                    self.statusMessage = "⚠️ 録画をキャンセルしました (PC待機中)"
                    self.pollNextCommand()
                }
            }
        }
    }
    
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        let useChunking = self.isTestModeRecording && self.chunkDurationSec >= 5.0
        if useChunking {
            let finishedIdx = self.currentChunkIndex
            let shouldRoll = self.isRollingChunk && self.isRecording
            if shouldRoll {
                self.isRollingChunk = false
                self.currentChunkIndex += 1
                let nextIdx = self.currentChunkIndex
                let nextURL = FileManager.default.temporaryDirectory.appendingPathComponent("swing_chunk_\(nextIdx).mp4")
                try? FileManager.default.removeItem(at: nextURL)
                sessionQueue.async { [weak self] in
                    guard let self = self, self.isRecording else { return }
                    if !self.movieOutput.isRecording {
                        self.movieOutput.startRecording(to: nextURL, recordingDelegate: self)
                    }
                    if !self.chunkPlanSeconds.isEmpty {
                        self.scheduleNextChunkRollFromPlan()
                    }
                }
                uploadChunkVideo(fileURL: outputFileURL, chunkIndex: finishedIdx, isFinal: false)
                return
            } else {
                sessionQueue.async {
                    if let prevConn = self.videoDataOutput.connection(with: .video) {
                        prevConn.isEnabled = true
                    }
                }
                uploadChunkVideo(fileURL: outputFileURL, chunkIndex: finishedIdx, isFinal: true)
                return
            }
        }

        sessionQueue.async {
            if let prevConn = self.videoDataOutput.connection(with: .video) {
                prevConn.isEnabled = true
            }
        }
        if let err = error as NSError? {
            let finishedOK = (err.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
            let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputFileURL.path)[.size] as? Int64) ?? 0
            if !finishedOK && fileSize < 10000 {
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.isUploading = false
                    self.statusMessage = "❌ 録画エラー: \(err.localizedDescription)"
                    self.pollNextCommand()
                }
                return
            }
        }
        if self.isShareRecordingMode {
            sessionQueue.async {
                if let device = self.currentVideoDevice() {
                    self.applyLockedHighFPS(to: device)
                }
            }
            uploadShareVideo(fileURL: outputFileURL)
            return
        }
        uploadVideo(fileURL: outputFileURL)
    }

    // ─────────────────────────────────────────────
    // 共有動画 (1080p 60fps 4分) アップロード -> 126 PC /api/share/upload
    // ─────────────────────────────────────────────
    private func uploadShareVideo(fileURL: URL) {
        let c1 = currentControllerIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let c2 = currentAnalysisIP.trimmingCharacters(in: .whitespacesAndNewlines)
        var targetIPs: [String] = []
        if !c2.isEmpty { targetIPs.append(c2) }
        if !c1.isEmpty && !targetIPs.contains(c1) { targetIPs.append(c1) }
        let sid = self.shareSessionId
        let slot = self.shareSlot
        let role = self.currentCameraRole

        DispatchQueue.main.async {
            self.isRecording = false
            self.isUploading = true
            self.statusMessage = "📤 共有動画 (1080p 60fps) を126 PCへ送信中..."
        }

        func finishShare(_ msg: String) {
            try? FileManager.default.removeItem(at: fileURL)
            DispatchQueue.main.async {
                self.isShareRecordingMode = false
                self.shareSessionId = ""
                self.isUploading = false
                self.statusMessage = msg
                self.applyCameraPowerState()
                self.pollNextCommand()
            }
        }

        guard let targetIP = targetIPs.first else {
            finishShare("❌ 送信先IPが未設定です")
            return
        }
        let cleanIP = targetIP.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "https://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let urlStr = "http://\(cleanIP):8080/api/share/upload?session_id=\(sid)&slot=\(slot)&camera=\(role)"
        guard let url = URL(string: urlStr) else {
            finishShare("❌ 共有アップロードURL生成失敗")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 300

        let task = self.chunkUploadSession.uploadTask(with: req, fromFile: fileURL) { _, response, error in
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), error == nil {
                finishShare("✅ 共有動画送信完了 (1080p 60fps)")
            } else {
                finishShare("⚠️ 共有動画送信エラー: \(error?.localizedDescription ?? "HTTP error")")
            }
        }
        task.resume()
    }

    // ─────────────────────────────────────────────
    // テスト撮影用 30秒チャンク先行アップロード（126解析PCへ直接送信・録画継続）
    // ─────────────────────────────────────────────
    private func uploadChunkVideo(fileURL: URL, chunkIndex: Int, isFinal: Bool) {
        let ud = UserDefaults.standard
        let u1 = (ud.object(forKey: "uploadIp1") != nil ? ud.bool(forKey: "uploadIp1") : true)
        let u2 = (ud.object(forKey: "uploadIp2") != nil ? ud.bool(forKey: "uploadIp2") : true)
        let c1 = currentControllerIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let c2 = currentAnalysisIP.trimmingCharacters(in: .whitespacesAndNewlines)

        // 126解析PCを優先（直接受信で最短）、未設定・オフライン時はコントローラーPC経由でプロキシ
        var candidateIPs: [String] = []
        if u2 && !c2.isEmpty { candidateIPs.append(c2) }
        if u1 && !c1.isEmpty && !candidateIPs.contains(c1) { candidateIPs.append(c1) }
        if candidateIPs.isEmpty {
            if !c2.isEmpty { candidateIPs.append(c2) }
            else if !c1.isEmpty { candidateIPs.append(c1) }
        }

        let sid = self.chunkSessionId
        let mode = self.chunkAnalysisMode
        let stepP = self.chunkStepParam
        let role = self.currentCameraRole

        func finishFinal(msg: String) {
            try? FileManager.default.removeItem(at: fileURL)
            if isFinal {
                DispatchQueue.main.async {
                    self.isTestModeRecording = false
                    self.chunkDurationSec = 0
                    self.chunkSessionId = ""
                    self.isUploading = false
                    self.statusMessage = msg
                    self.applyCameraPowerState()
                    self.pollNextCommand()
                }
            } else {
                DispatchQueue.main.async {
                    if self.isRecording {
                        self.statusMessage = msg
                    }
                }
            }
        }

        guard !candidateIPs.isEmpty else {
            finishFinal(msg: "⚠️ チャンク送信先IPが未設定です")
            return
        }

        // 単一URLSession再利用 + カメラ内直列キュー送信（Wi-Fi衝突＆TCP再接続ロスを防止）
        chunkUploadQueue.async { [weak self] in
            guard let self = self else { return }
            var uploaded = false
            var uploadedIP = ""
            for targetIP in candidateIPs {
                let finalFlag = isFinal ? 1 : 0
                let urlStr = "http://\(targetIP):8080/api/test_capture/upload_chunk?camera=\(role)&session_id=\(sid)&chunk_idx=\(chunkIndex)&is_final=\(finalFlag)&mode=\(mode)\(stepP)"
                guard let url = URL(string: urlStr) else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 180

                let sem = DispatchSemaphore(value: 0)
                var ok = false
                self.chunkUploadSession.uploadTask(with: request, fromFile: fileURL) { _, response, _ in
                    if let httpRes = response as? HTTPURLResponse, httpRes.statusCode == 200 {
                        ok = true
                    }
                    sem.signal()
                }.resume()
                sem.wait()

                if ok {
                    uploaded = true
                    uploadedIP = targetIP
                    break
                }
            }
            if uploaded {
                if isFinal {
                    finishFinal(msg: "✅ 最終チャンク#\(chunkIndex) 送信完了！(-> \(uploadedIP))")
                } else {
                    finishFinal(msg: "🔴 録画中 (⚡チャンク#\(chunkIndex) 送信済 -> \(uploadedIP))")
                }
            } else {
                finishFinal(msg: "❌ チャンク#\(chunkIndex) 送信失敗")
            }
        }
    }
    
    // ─────────────────────────────────────────────
    // 登録されているオンラインPCへ動画アップロード（オフラインPCは1.5秒疎通確認で即時スキップ）
    // ─────────────────────────────────────────────
    private func uploadVideo(fileURL: URL) {
        let ud = UserDefaults.standard
        let u1 = (ud.object(forKey: "uploadIp1") != nil ? ud.bool(forKey: "uploadIp1") : true)
        let u2 = (ud.object(forKey: "uploadIp2") != nil ? ud.bool(forKey: "uploadIp2") : true)
        let u3 = (ud.object(forKey: "uploadIp3") != nil ? ud.bool(forKey: "uploadIp3") : true)

        var checkedTargets: [String] = []
        let c1 = currentControllerIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let c2 = currentAnalysisIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let c3 = currentThirdIP.trimmingCharacters(in: .whitespacesAndNewlines)
        if u1 && !c1.isEmpty { checkedTargets.append(c1) }
        if u2 && !c2.isEmpty && !checkedTargets.contains(c2) { checkedTargets.append(c2) }
        if u3 && !c3.isEmpty && !checkedTargets.contains(c3) { checkedTargets.append(c3) }

        guard !checkedTargets.isEmpty else {
            DispatchQueue.main.async {
                self.isTestModeRecording = false
                self.statusMessage = "⚠️ 動画送信先PCにチェックがありません"
                self.isUploading = false
                self.applyCameraPowerState()
                self.pollNextCommand()
            }
            return
        }

        // チェック済みPCに対して1.5秒の軽量疎通確認を行い、オンラインPCのみへ送信
        let probeConfig = URLSessionConfiguration.ephemeral
        probeConfig.waitsForConnectivity = false
        probeConfig.timeoutIntervalForRequest = 1.5
        probeConfig.timeoutIntervalForResource = 1.8
        let probeSession = URLSession(configuration: probeConfig)
        let probeGroup = DispatchGroup()
        var onlineTargets: [String] = []
        let probeLock = NSLock()

        for ip in checkedTargets {
            guard let pUrl = URL(string: "http://\(ip):8080/api/camera_status") else { continue }
            probeGroup.enter()
            var pReq = URLRequest(url: pUrl)
            pReq.httpMethod = "GET"
            pReq.timeoutInterval = 1.5
            probeSession.dataTask(with: pReq) { _, resp, _ in
                if let h = resp as? HTTPURLResponse, h.statusCode == 200 {
                    probeLock.lock()
                    onlineTargets.append(ip)
                    probeLock.unlock()
                }
                probeGroup.leave()
            }.resume()
        }

        probeGroup.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            guard let self = self else { return }
            let targets = onlineTargets.isEmpty ? checkedTargets : checkedTargets.filter { onlineTargets.contains($0) }
            let zoomStr = String(format: "%.2f", Double(self.currentZoomFactor))
            let peerParam = self.peerIpsQueryParam()
            let testParam = self.isTestModeRecording ? "&test_mode=1" : ""

            let config = URLSessionConfiguration.default
            config.waitsForConnectivity = false
            let session = URLSession(configuration: config)

            let group = DispatchGroup()
            var okTargets: [String] = []
            var lastErr = ""
            let lock = NSLock()

            DispatchQueue.main.async {
                self.statusMessage = "⏳ 送信中 (-> \(targets.joined(separator: ", ")))..."
            }

            for targetIP in targets {
                guard let url = URL(string: "http://\(targetIP):8080/api/analyze_video?camera=\(self.currentCameraRole)&zoom=\(zoomStr)&dual_sent=1\(testParam)\(peerParam)") else {
                    continue
                }
                group.enter()
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 180

                let task = session.uploadTask(with: request, fromFile: fileURL) { _, response, error in
                    lock.lock()
                    if let httpRes = response as? HTTPURLResponse, httpRes.statusCode == 200 {
                        okTargets.append(targetIP)
                    } else if let error = error {
                        lastErr += "\(targetIP):\(error.localizedDescription) "
                    } else {
                        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                        lastErr += "\(targetIP):HTTP\(code) "
                    }
                    lock.unlock()
                    group.leave()
                }
                task.resume()
            }

            group.notify(queue: .main) { [weak self] in
                guard let self = self else { return }
                self.isTestModeRecording = false
                self.isUploading = false
                if !okTargets.isEmpty {
                    self.statusMessage = "✅ 送信完了！(-> \(okTargets.joined(separator: ", ")) / \(self.currentCameraRole))"
                } else {
                    self.statusMessage = "❌ 送信失敗: \(lastErr)"
                }
                self.applyCameraPowerState()
                self.pollNextCommand()
            }
        }
    }

    // ─────────────────────────────────────────────
    // 毎秒2コマ (2fps) リアルタイムプレビュー配信
    // ─────────────────────────────────────────────
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // 録画中・アップロード中・カメラ非動作中はプレビュー配信をスキップしてリソース保護
        guard isCameraRunning, !isRecording, !isUploading, isListening, !isSendingPreview else { return }
        
        let now = Date().timeIntervalSince1970
        guard now - lastPreviewSentTime >= 0.5 else { return } // 0.5秒おき (毎秒2コマ)
        
        lastPreviewSentTime = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        
        // 向き回転の適用 (0° / 90° / 180° / 270°) - デフォルト90°で左倒れ解消
        var orientedImage = ciImage
        switch currentRotationAngle {
        case 90:
            orientedImage = ciImage.oriented(.right) // 時計回り90度 (左倒れ完全解消)
        case 180:
            orientedImage = ciImage.oriented(.down)  // 180度
        case 270:
            orientedImage = ciImage.oriented(.left)  // 反時計回り90度
        default:
            break // 0度 (未回転)
        }
        
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let cgImage = context.createCGImage(orientedImage, from: orientedImage.extent) else { return }
        
        let image = UIImage(cgImage: cgImage)
        guard let jpegData = image.jpegData(compressionQuality: 0.85) else { return }
        
        sendPreviewFrame(jpegData)
    }
    
    private var latestPitch: Double? = nil
    private var latestRoll: Double? = nil

    private func sendPreviewFrame(_ data: Data) {
        let targets = registeredPCIPs()
        guard !targets.isEmpty else { return }
        let zoomStr = String(format: "%.2f", Double(currentZoomFactor))
        let peerParam = peerIpsQueryParam()
        let group = DispatchGroup()
        isSendingPreview = true
        for cleanIP in targets {
            var urlStr = "http://\(cleanIP):8080/api/preview_frame?camera=\(currentCameraRole)&zoom=\(zoomStr)\(peerParam)"
            if let p = latestPitch, let r = latestRoll {
                urlStr += String(format: "&pitch=%.2f&roll=%.2f", p, r)
            }
            guard let url = URL(string: urlStr) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
            request.timeoutInterval = 1.5
            group.enter()
            URLSession.shared.dataTask(with: request) { _, _, _ in
                group.leave()
            }.resume()
        }
        group.notify(queue: DispatchQueue.global()) { [weak self] in
            self?.isSendingPreview = false
        }
    }

    // ─────────────────────────────────────────────
    // PC指示による12MP高解像度キャリブ静止画撮影 ＆ 送信 (/api/calib_frame)
    // ─────────────────────────────────────────────
    func captureHighResCalibPhoto() {
        guard !isRecording, !isCapturingCalibPhoto else { return }
        isCapturingCalibPhoto = true
        DispatchQueue.main.async {
            self.statusMessage = "📸 240fps同画角(16:9)キャリブ静止画を撮影中..."
        }
        sessionQueue.async {
            self.session.beginConfiguration()
            if self.session.outputs.contains(self.movieOutput) {
                self.session.removeOutput(self.movieOutput)
            }
            // ※ .photo (4:3 12MP) に切り替えると240fps録画(16:9)と画角(FOV)が約10%ズレるため、
            //    .inputPriority を維持し、saved240Format と同一 videoFieldOfView の最高解像度 16:9 フォーマットで撮影する
            self.session.sessionPreset = .inputPriority
            if !self.session.outputs.contains(self.photoOutput), self.session.canAddOutput(self.photoOutput) {
                self.photoOutput.isHighResolutionCaptureEnabled = false
                self.session.addOutput(self.photoOutput)
            }
            if let device = self.currentVideoDevice(),
               let refFmt = self.saved240Format {
                let refFov = refFmt.videoFieldOfView
                var bestCalibFmt: AVCaptureDevice.Format = refFmt
                var bestPixels: Int32 = 0
                for fmt in device.formats {
                    let dims = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
                    let aspect = Double(dims.width) / Double(max(dims.height, 1))
                    let fovDiff = abs(fmt.videoFieldOfView - refFov)
                    let pix = dims.width * dims.height
                    if abs(aspect - (16.0 / 9.0)) < 0.04 && fovDiff < 1.5 && pix > bestPixels {
                        bestPixels = pix
                        bestCalibFmt = fmt
                    }
                }
                do {
                    try device.lockForConfiguration()
                    device.activeFormat = bestCalibFmt
                    let hwZoom: CGFloat = self.isUsingUltraWide ? 1.0 : max(1.0, min(self.currentZoomFactor, device.activeFormat.videoMaxZoomFactor))
                    device.videoZoomFactor = hwZoom
                    device.unlockForConfiguration()
                } catch {}
            }
            self.session.commitConfiguration()

            if let pConn = self.photoOutput.connection(with: .video), pConn.isVideoOrientationSupported {
                switch self.currentRotationAngle {
                case 90: pConn.videoOrientation = .portrait
                case 180: pConn.videoOrientation = .landscapeLeft
                case 270: pConn.videoOrientation = .portraitUpsideDown
                default: pConn.videoOrientation = .landscapeRight
                }
            }

            self.sessionQueue.asyncAfter(deadline: .now() + 0.35) {
                let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.isHighResolutionPhotoEnabled = false
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    private func restore240fpsAfterCalibPhoto() {
        sessionQueue.async {
            self.session.beginConfiguration()
            if self.session.outputs.contains(self.photoOutput) {
                self.session.removeOutput(self.photoOutput)
            }
            self.session.sessionPreset = .inputPriority
            if !self.session.outputs.contains(self.movieOutput), self.session.canAddOutput(self.movieOutput) {
                self.session.addOutput(self.movieOutput)
            }
            self.session.commitConfiguration()
            if let device = self.currentVideoDevice() {
                self.applyLockedHighFPS(to: device)
            }
            self.updateMovieOrientation()
            self.isCapturingCalibPhoto = false
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        defer { restore240fpsAfterCalibPhoto() }
        guard error == nil, let rawData = photo.fileDataRepresentation() else {
            DispatchQueue.main.async { self.statusMessage = "⚠️ キャリブ静止画撮影エラー" }
            return
        }
        let targets = registeredPCIPs()
        guard !targets.isEmpty else { return }
        let zoomStr = String(format: "%.2f", Double(currentZoomFactor))
        let peerParam = peerIpsQueryParam()
        let group = DispatchGroup()
        var okCount = 0
        let lock = NSLock()
        for cleanIP in targets {
            var urlStr = "http://\(cleanIP):8080/api/calib_frame?camera=\(currentCameraRole)&zoom=\(zoomStr)\(peerParam)"
            if let p = latestPitch, let r = latestRoll {
                urlStr += String(format: "&sensor_pitch=%.2f&sensor_roll=%.2f", p, r)
            }
            guard let url = URL(string: urlStr) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 6.0
            group.enter()
            URLSession.shared.uploadTask(with: request, from: rawData) { _, resp, _ in
                if (resp as? HTTPURLResponse)?.statusCode == 200 {
                    lock.lock(); okCount += 1; lock.unlock()
                }
                group.leave()
            }.resume()
        }
        group.notify(queue: .main) {
            self.statusMessage = okCount > 0 ? "✅ 12MPキャリブ静止画送信完了 (\(okCount)/\(targets.count)台)" : "⚠️ キャリブ送信失敗"
        }
    }
    
    // ─────────────────────────────────────────────
    // 重力センサーによる動画の向き自動検知 (0, 90, 180, 270) & 傾き計測
    // ─────────────────────────────────────────────
    private let motionManager = CMMotionManager()

    func startGravityOrientationTracker() {
        guard motionManager.isDeviceMotionAvailable else { return }
        if motionManager.isDeviceMotionActive { return }
        motionManager.deviceMotionUpdateInterval = 0.2
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let self = self, let motion = motion else { return }
            if self.isRecording { return }
            let gx = motion.gravity.x
            let gy = motion.gravity.y
            // 端末がほぼ水平に寝ている場合は直前の向きを維持
            if abs(gx) < 0.30 && abs(gy) < 0.30 { return }
            let detected: Int
            if abs(gy) > abs(gx) + 0.15 {
                // iOS gravity は下向き: 通常縦持ち(gy < 0) -> 90°, 逆さ縦持ち(gy > 0) -> 270°
                detected = (gy <= 0) ? 90 : 270
            } else if abs(gx) > abs(gy) + 0.15 {
                // 反時計回り90°横持ち(gx < 0, .landscapeRight) -> 0°, 時計回り90°横持ち(gx > 0, .landscapeLeft) -> 180°
                detected = (gx <= 0) ? 0 : 180
            } else {
                return
            }
            if detected != self.currentRotationAngle {
                self.currentRotationAngle = detected
                self.updateMovieOrientation()
                print(String(format: "[GravityOrient] 🔄 自動検知 -> %d° (gx=%.2f, gy=%.2f)", detected, gx, gy))
            }
        }
    }

    func stopGravityOrientationTracker() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
    }

    func measureAndSendTilt() {
        guard motionManager.isDeviceMotionAvailable else {
            print("[MotionTilt] ⚠️ ジャイロ・加速度センサーが利用不可です")
            return
        }

        let handleMotion: (CMDeviceMotion) -> Void = { [weak self] motion in
            guard let self = self else { return }
            let gz = motion.gravity.z
            let gx = motion.gravity.x
            // 横向き（Landscape）設置時の上下の傾き (Pitch角)
            // gravity.z: 水平時 0.0, 見上げ時 -1.0, 見下げ時 +1.0
            let pitch = asin(max(-1.0, min(1.0, -gz))) * (180.0 / .pi)
            let roll = gx * (180.0 / .pi)

            self.latestPitch = pitch
            self.latestRoll = roll

            print(String(format: "[MotionTilt] 📐 PC指示により傾き計測完了: カメラ=%@, Pitch=%+.2f°, Roll=%+.2f°", self.currentCameraRole, pitch, roll))
            self.sendTiltDataToPC(pitch: pitch, roll: roll)
        }

        if let current = motionManager.deviceMotion {
            handleMotion(current)
            return
        }

        startGravityOrientationTracker()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            if let m = self?.motionManager.deviceMotion {
                handleMotion(m)
            }
        }
    }
    
    private func sendTiltDataToPC(pitch: Double, roll: Double) {
        let targets = registeredPCIPs()
        guard !targets.isEmpty else { return }
        let payload: [String: Any] = [
            "camera": currentCameraRole,
            "pitch": pitch,
            "roll": roll,
            "timestamp": Date().timeIntervalSince1970
        ]
        let bodyData = try? JSONSerialization.data(withJSONObject: payload)
        for cleanIP in targets {
            guard let url = URL(string: "http://\(cleanIP):8080/api/camera_tilt") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 3.0
            request.httpBody = bodyData
            URLSession.shared.dataTask(with: request) { _, _, error in
                if let error = error {
                    print("[MotionTilt] ❌ PC(\(cleanIP))への傾き送信失敗:", error.localizedDescription)
                } else {
                    print("[MotionTilt] ✅ PC(\(cleanIP))へ傾きデータを正常送信完了")
                }
            }.resume()
        }
    }
    
    private func sanitizeIP(_ ip: String) -> String {
        return ip.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: ":8080", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

// ─────────────────────────────────────────────
// カメラプレビュー (AVCaptureVideoPreviewLayer を layerClass として保持し 0x0 フレーム問題を完全解消)
// ─────────────────────────────────────────────
class PreviewUIView: UIView {
    override class var layerClass: AnyClass {
        return AVCaptureVideoPreviewLayer.self
    }
    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        return layer as! AVCaptureVideoPreviewLayer
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.backgroundColor = .black
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        if let conn = view.videoPreviewLayer.connection, conn.isVideoOrientationSupported {
            conn.videoOrientation = .portrait
        }
        return view
    }
    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        if uiView.videoPreviewLayer.session !== session {
            uiView.videoPreviewLayer.session = session
        }
    }
}

// ─────────────────────────────────────────────
// チャープ音（5kHz -> 12kHz, 70ms）高精度・超低負荷 リアルタイム検出エンジン
// ─────────────────────────────────────────────
class ChirpAudioDetector: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var chirpCount: Int = 0
    @Published var isRecentlyDetected: Bool = false
    @Published var statusText: String = "マイク停止中"
    @Published var detectionThreshold: Float = 0.18 // 判定閾値（0.35から0.18へ引き下げ）
    @Published var lastPeakCorrelation: Float = 0.0 // 直近のピークNCC相関値（視認用）
    
    private let audioEngine = AVAudioEngine()
    private let processingQueue = DispatchQueue(label: "com.amsp.chirpProcessing", qos: .userInitiated)
    
    // チャープ波形パラメータ (2kHz -> 5kHz / 70ms: NS4168スピーカー最高音圧帯 & 環境ノイズ分離)
    private let fStart: Double = 2000.0
    private let fEnd: Double = 5000.0
    private let chirpDuration: Double = 0.070 // 70ms
    
    // サンプルレート別 参照チャープ波形 (直交I/Q成分: 位相ずれに左右されない直交検波)
    private var referenceChirpI: [Float] = []
    private var referenceChirpQ: [Float] = []
    private var referenceNorm: Float = 1.0
    private var configuredSampleRate: Double = 0.0
    
    // バッファ境界またぎ対策のオーバーラップ保持
    private var overlapBuffer: [Float] = []
    
    // デバウンス用 (多重カウント防止)
    private var lastDetectionTimestamp: TimeInterval = 0
    private let debounceInterval: TimeInterval = 0.35 // 350ms
    private var bannerHideWorkItem: DispatchWorkItem?
    
    init() {
        // デフォルト44100Hzで事前初期化
        updateReferenceChirp(sampleRate: 44100.0)
    }
    
    private func updateReferenceChirp(sampleRate: Double) {
        guard sampleRate > 0, sampleRate != configuredSampleRate else { return }
        configuredSampleRate = sampleRate
        
        let nSamples = Int(sampleRate * chirpDuration)
        referenceChirpI = [Float](repeating: 0, count: nSamples)
        referenceChirpQ = [Float](repeating: 0, count: nSamples)
        let k = (fEnd - fStart) / chirpDuration
        
        var sumSq: Float = 0.0
        for i in 0..<nSamples {
            let t = Double(i) / sampleRate
            let phase = 2.0 * .pi * (fStart * t + 0.5 * k * t * t)
            // Tukey窓（端部3msのみフェード）
            let fadeSamples = max(1, Int(sampleRate * 0.003))
            var w: Double = 1.0
            if i < fadeSamples {
                w = 0.5 * (1.0 - cos(.pi * Double(i) / Double(fadeSamples)))
            } else if i >= nSamples - fadeSamples {
                w = 0.5 * (1.0 - cos(.pi * Double(nSamples - 1 - i) / Double(fadeSamples)))
            }
            let valI = Float(w * sin(phase))
            let valQ = Float(w * cos(phase))
            referenceChirpI[i] = valI
            referenceChirpQ[i] = valQ
            sumSq += valI * valI
        }
        referenceNorm = max(1e-6, sqrt(sumSq))
    }
    
    func startDetection() {
        guard !isRunning else { return }
        
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if !granted {
                    self.statusText = "❌ マイク権限が拒否されています"
                    print("[ChirpDetector] ⚠️ マイク権限が拒否されています")
                    return
                }
                self.startAudioEngine()
            }
        }
    }
    
    private func startAudioEngine() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true)
            
            let inputNode = audioEngine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            let sampleRate = inputFormat.sampleRate > 0 ? inputFormat.sampleRate : 44100.0
            
            updateReferenceChirp(sampleRate: sampleRate)
            overlapBuffer.removeAll()
            
            // オンになった瞬間にカウントをリセットして監視開始
            chirpCount = 0
            isRecentlyDetected = false
            
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, time in
                guard let self = self else { return }
                self.processAudioBuffer(buffer: buffer)
            }
            
            try audioEngine.start()
            isRunning = true
            statusText = "🔊 マイク監視中 (2kHz-5kHz 待機)"
            print("[ChirpDetector] ✅ マイク監視開始 (SR: \(sampleRate)Hz)")
        } catch {
            statusText = "❌ マイク起動エラー: \(error.localizedDescription)"
            isRunning = false
            print("[ChirpDetector] Audio engine start error:", error)
        }
    }
    
    func stopDetection() {
        guard isRunning else { return }
        
        audioEngine.stop()
        audioEngine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        
        isRunning = false
        statusText = "🔇 マイク停止 (検出総数: \(chirpCount)回)"
        print("[ChirpDetector] ⏹ マイク停止 (オフ時検出数: \(chirpCount)回)")
    }
    
    func resetCount() {
        chirpCount = 0
        isRecentlyDetected = false
    }
    
    private func processAudioBuffer(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        
        let newSamples = Array(UnsafeBufferPointer(start: channelData, count: frameCount))
        
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            
            // 直前のオーバーラップデータと結合
            let fullData = self.overlapBuffer + newSamples
            let refLen = self.referenceChirpI.count
            guard fullData.count >= refLen else {
                self.overlapBuffer = fullData
                return
            }
            
            // スライディング直交正規化相互相関 (Quadrature NCC)
            // キャリア位相(φ)依存性を完全排除し、微細ステップ(4サンプル)でピークを確実に捕捉
            let step = 4
            let maxIndex = fullData.count - refLen
            var maxCorrelation: Float = 0.0
            
            let refI = self.referenceChirpI
            let refQ = self.referenceChirpQ
            let refNorm = self.referenceNorm
            
            for i in stride(from: 0, through: maxIndex, by: step) {
                var dotI: Float = 0.0
                var dotQ: Float = 0.0
                fullData.withUnsafeBufferPointer { fullPtr in
                    guard let basePtr = fullPtr.baseAddress else { return }
                    vDSP_dotpr(basePtr + i, 1, refI, 1, &dotI, vDSP_Length(refLen))
                    vDSP_dotpr(basePtr + i, 1, refQ, 1, &dotQ, vDSP_Length(refLen))
                }
                
                // シグナル局所エネルギーの算出
                var sigEnergySq: Float = 0.0
                fullData.withUnsafeBufferPointer { fullPtr in
                    guard let basePtr = fullPtr.baseAddress else { return }
                    vDSP_svesq(basePtr + i, 1, &sigEnergySq, vDSP_Length(refLen))
                }
                
                let sigNorm = sqrt(sigEnergySq)
                if sigNorm > 1e-4 {
                    let iqMag = sqrt(dotI * dotI + dotQ * dotQ)
                    let ncc = iqMag / (sigNorm * refNorm)
                    if ncc > maxCorrelation {
                        maxCorrelation = ncc
                    }
                }
            }
            
            // 次回用に最後の (refLen - 1) サンプルをオーバーラップとして保持
            let keepCount = min(refLen - 1, fullData.count)
            self.overlapBuffer = Array(fullData.suffix(keepCount))
            
            // しきい値判定 (直交NCC >= detectionThreshold: 0.18 で遠距離・騒音下でも確実に検出)
            let now = Date().timeIntervalSince1970
            if maxCorrelation >= self.detectionThreshold {
                if now - self.lastDetectionTimestamp > self.debounceInterval {
                    self.lastDetectionTimestamp = now
                    print(String(format: "[ChirpDetector] ⚡⚡⚡ CHIRP DETECTED! NCC=%.3f (Threshold=%.2f) at %@", maxCorrelation, self.detectionThreshold, Date().description))
                    
                    DispatchQueue.main.async {
                        self.chirpCount += 1
                        self.isRecentlyDetected = true
                        self.lastPeakCorrelation = maxCorrelation
                        
                        // 1.5秒後にバナーを自動非表示
                        self.bannerHideWorkItem?.cancel()
                        let item = DispatchWorkItem { [weak self] in
                            self?.isRecentlyDetected = false
                        }
                        self.bannerHideWorkItem = item
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: item)
                    }
                }
            } else if maxCorrelation > 0.08 {
                // しきい値未満でも微弱な相関があった場合に直近ピークを記録（感度調整・視認用）
                DispatchQueue.main.async {
                    self.lastPeakCorrelation = maxCorrelation
                }
            }
        }
    }
}



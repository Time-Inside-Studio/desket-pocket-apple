import SwiftUI

struct StartPrompt: View {
    @Environment(Pocket.self) private var app
    var body: some View {
        let first = app.characters.isEmpty
        ContentUnavailableView {
            VStack(spacing: 20) {
                ZStack {
                    Circle().fill(.indigo.opacity(0.1).gradient)
                    Image("desket_icon").resizable().scaledToFit().padding(14)
                }.frame(width: 116, height: 116).accessibilityHidden(true)
                Text(first ? "添加第一个伙伴" : "选择一位伙伴").font(.title2.bold())
            }
        } description: {
            Text(first ? "从“文件”导入 .petpkg 角色包，\n就能和伙伴聊天、互动和换装。" : "从角色库选择角色，继续上次的陪伴。")
        } actions: {
            Button {
                if first { app.importing = true } else { app.open(.characters) }
            } label: {
                Label(first ? "导入角色包" : "打开角色库", systemImage: first ? "folder.badge.plus" : "person.2")
                    .padding(.horizontal, 16)
            }.buttonStyle(.borderedProminent).controlSize(.large).disabled(app.busy)
            if first {
                Button("资源包管理", systemImage: "shippingbox") { app.open(.resources) }
                    .buttonStyle(.borderless).padding(.top, 4)
            }
        }
    }
}

struct Home: View {
    @Environment(Pocket.self) private var app
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        if let pack = app.current, let textures = app.textures {
            List {
                Section {
                    VStack(spacing: 18) {
                        let layout =
                            type.isAccessibilitySize
                            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 20))
                        layout {
                            Portrait(frame: app.player.frame, textures: textures, started: app.player.started)
                                .frame(width: 100, height: 116)
                                .allowsHitTesting(false).accessibilityHidden(true)
                                .onScrollVisibilityChange(threshold: 0.15) { app.homePortraitVisible = $0 }
                            VStack(alignment: .leading, spacing: 7) {
                                Text(pack.name).font(.title2.bold())
                                let asleep = app.view.flag("sleeping")
                                Label(asleep ? "休息中" : "正在陪伴", systemImage: asleep ? "moon.zzz.fill" : "heart.fill")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(asleep ? Color.indigo : .pink)
                                if let work = app.collectionPack(for: pack) {
                                    Text(work.name).font(.subheadline).foregroundStyle(.secondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Meters()
                        layout {
                            Button {
                                app.open(.stage)
                            } label: {
                                Label("进入陪伴", systemImage: "heart").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent)
                            Button {
                                app.open(.stage, chat: true)
                            } label: {
                                Label("对话", systemImage: "bubble.left").frame(maxWidth: .infinity)
                            }.buttonStyle(.bordered)
                        }.controlSize(.large)
                    }.padding(.vertical, 12)
                }
                Section("与伙伴相处") {
                    Button {
                        app.open(.wardrobe)
                    } label: {
                        Label("衣柜", systemImage: Page.wardrobe.symbol)
                    }.disabled(app.busy)
                    links([.memory, .events, .book])
                }
                Section("空间管理") {
                    Button {
                        app.open(.characters)
                    } label: {
                        Label("切换角色", systemImage: Page.characters.symbol)
                    }
                    links([.resources, .model])
                }
            }.grouped()
        } else {
            StartPrompt()
        }
    }
}

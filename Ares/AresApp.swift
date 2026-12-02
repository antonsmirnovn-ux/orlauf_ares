import Combine
import SwiftUI
import UIKit

@main
@MainActor
struct AresApp: App {
    var body: some Scene {
        WindowGroup { WorkoutScreen() }
    }
}

@MainActor
private struct WorkoutScreen: View {
    private let accent = Color(red: 0.83, green: 0.96, blue: 0.46)
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    private let catalog = try? Catalog.load()

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bike = AresBluetooth()
    @AppStorage("easyLevel") private var easyLevel = 1
    @AppStorage("steadyLevel") private var steadyLevel = 2
    @AppStorage("tempoLevel") private var tempoLevel = 3
    @AppStorage("levelsConfirmed") private var levelsConfirmed = false

    @State private var draftEasy = 1
    @State private var draftSteady = 2
    @State private var draftTempo = 3
    @State private var showsLevels = false
    @State private var minutes = 50
    @State private var intensity = "all"
    @State private var selectedTemplate = "endurance"
    @State private var activeWorkout: Workout?
    @State private var elapsed = 0.0
    @State private var lastTick: TimeInterval?
    @State private var levelReduction = 0
    @State private var completed = false

    private var running: Bool { lastTick != nil }
    private var options: [Workout] {
        let options = catalog?.options(minutes: minutes) ?? []
        return options.filter { intensity == "all" || $0.intensity == intensity }
    }
    private var selection: Workout? {
        options.first(where: { $0.template == selectedTemplate }) ?? options.first
    }
    private var currentSegment: (index: Int, end: Int)? {
        guard let activeWorkout else { return nil }
        var end = 0
        for (index, segment) in activeWorkout.segments.enumerated() {
            end += segment.durationSeconds
            if elapsed < Double(end) { return (index, end) }
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    connectionBar
                    if let activeWorkout {
                        workoutPanel(activeWorkout)
                    } else if catalog == nil {
                        Text("Не удалось открыть каталог тренировок.").foregroundStyle(.secondary)
                    } else {
                        setupPanel
                    }
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.08, green: 0.09, blue: 0.09).ignoresSafeArea())
            .navigationTitle("Orlauf Ares")
            .toolbar {
                if activeWorkout == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: editLevels) {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .accessibilityLabel("Уровни нагрузки")
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(accent)
        .sheet(isPresented: $showsLevels) { levelsSheet }
        .onReceive(timer) { _ in tick() }
        .onChange(of: bike.ready) { _, isReady in
            if !isReady { pause() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { pause() }
        }
        .onChange(of: running) { _, isRunning in
            UIApplication.shared.isIdleTimerDisabled = isRunning
        }
    }

    private var connectionBar: some View {
        HStack(spacing: 10) {
            Circle().fill(bike.ready ? accent : Color.secondary).frame(width: 8, height: 8)
            Text(bike.status).font(.subheadline)
            Spacer()
            if !bike.ready {
                Button(bike.connecting ? "Подключаем…" : "Подключить", action: bike.connect)
                    .font(.subheadline.bold())
                    .disabled(bike.connecting)
            }
        }
        .padding(14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private var setupPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            if completed {
                Label("Тренировка завершена", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(accent)
            }
            Text("Длительность").font(.headline)
            HStack(spacing: 8) {
                ForEach(catalog?.presetDurationMinutes ?? [], id: \.self) { duration in
                    Button("\(duration)") { minutes = duration }
                        .font(.headline.monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(minutes == duration ? accent : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(minutes == duration ? Color.black : Color.white)
                        .accessibilityLabel("\(duration) мин")
                }
            }
            Stepper("Своё время · \(minutes) мин", value: $minutes, in: 30...180)
                .font(.subheadline)

            Text("Интенсивность").font(.headline)
            Picker("Интенсивность", selection: $intensity) {
                Text("Все").tag("all")
                Text("Легко").tag("easy")
                Text("Умеренно").tag("moderate")
                Text("Выше").tag("elevated")
            }
            .pickerStyle(.segmented)

            Text("Программа").font(.headline)
            ForEach(options) { workout in
                Button {
                    selectedTemplate = workout.template
                } label: {
                    HStack {
                        Text(workout.title).fontWeight(.medium)
                        Spacer()
                        if selection?.template == workout.template {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                        }
                    }
                    .foregroundStyle(Color.white)
                    .padding(12)
                    .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }
            if let selection {
                profile(selection, selected: nil)
                Button(levelsConfirmed ? "Старт" : "Настроить нагрузку") {
                    if levelsConfirmed { start(selection) } else { editLevels() }
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(Color.black)
                .controlSize(.large)
                .frame(maxWidth: .infinity)
                .disabled(levelsConfirmed && !bike.ready)
            }
        }
    }

    private var levelsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    levelPicker("Легко", value: $draftEasy)
                    levelPicker("Ровно", value: $draftSteady)
                    levelPicker("Тяжелее", value: $draftTempo)
                } footer: {
                    Text("Выбери привычные уровни Ares при комфортном темпе педалирования. «Легко» — минимальная нагрузка для твоих тренировок.")
                }
            }
            .navigationTitle("Уровни Ares")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { showsLevels = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        easyLevel = draftEasy
                        steadyLevel = draftSteady
                        tempoLevel = draftTempo
                        levelsConfirmed = true
                        showsLevels = false
                    }
                    .disabled(!(draftEasy <= draftSteady && draftSteady <= draftTempo))
                }
            }
        }
    }

    private func levelPicker(_ title: String, value: Binding<Int>) -> some View {
        Picker(title, selection: value) {
            ForEach(1...32, id: \.self) { Text("\($0)").tag($0) }
        }
        .pickerStyle(.menu)
    }

    private func editLevels() {
        draftEasy = easyLevel
        draftSteady = steadyLevel
        draftTempo = tempoLevel
        showsLevels = true
    }

    private func workoutPanel(_ workout: Workout) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(workout.title).font(.title2.bold())
            Text(formatTime(Double(workout.durationSeconds) - elapsed))
                .font(.system(size: 66, weight: .semibold, design: .monospaced))
                .minimumScaleFactor(0.65)
                .accessibilityLabel("Осталось \(formatTime(Double(workout.durationSeconds) - elapsed))")
            profile(workout, selected: currentSegment?.index)
            if let currentSegment {
                let segment = workout.segments[currentSegment.index]
                LabeledContent("Отрезок", value: running ? segment.title : "Пауза")
                LabeledContent("До смены отрезка", value: formatTime(Double(currentSegment.end) - elapsed))
            }
            LabeledContent("Уровень Ares", value: bike.level.map { String($0) } ?? "—")
            HStack {
                Button("Легче") {
                    levelReduction = min(31, levelReduction + 1)
                    applyEffort()
                }
                .disabled(!running || bike.level == 1)
                Button(running ? "Пауза" : "Продолжить") {
                    if running { pause() } else { resume() }
                }
                .disabled(!bike.ready)
            }
            .buttonStyle(.borderedProminent)
            .foregroundStyle(Color.black)
            .controlSize(.large)
            Button("Завершить", role: .destructive) { end(completed: false) }
                .padding(.top, 8)
        }
    }

    private func profile(_ workout: Workout, selected: Int?) -> some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(workout.segments.enumerated()), id: \.offset) { index, segment in
                    let fraction = Double(segment.durationSeconds) / Double(workout.durationSeconds)
                    Rectangle()
                        .fill(accent.opacity(index == selected ? 1 : 0.53))
                        .frame(width: proxy.size.width * CGFloat(fraction), height: barHeight(segment.effort))
                        .overlay(alignment: .trailing) { Rectangle().fill(.black.opacity(0.4)).frame(width: 1) }
                }
            }
            .frame(height: 52, alignment: .bottom)
        }
        .frame(height: 52)
        .accessibilityHidden(true)
    }

    private func barHeight(_ effort: Effort) -> CGFloat {
        switch effort {
        case .easy: return 18
        case .steady: return 33
        case .tempo: return 52
        }
    }

    private func start(_ workout: Workout) {
        guard bike.ready, levelsConfirmed else { return }
        activeWorkout = workout
        elapsed = 0
        levelReduction = 0
        completed = false
        resume()
    }

    private func resume() {
        guard bike.ready, activeWorkout != nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        applyEffort()
    }

    private func pause() {
        guard running else { return }
        lastTick = nil
        bike.setLevel(easyLevel)
    }

    private func end(completed: Bool) {
        pause()
        self.completed = completed
        activeWorkout = nil
    }

    private func tick() {
        guard let activeWorkout, let lastTick else { return }
        guard bike.ready else { pause(); return }
        let now = ProcessInfo.processInfo.systemUptime
        elapsed = min(elapsed + max(0, now - lastTick), Double(activeWorkout.durationSeconds))
        self.lastTick = now
        if elapsed >= Double(activeWorkout.durationSeconds) {
            end(completed: true)
        } else {
            applyEffort()
        }
    }

    private func applyEffort() {
        guard running, let activeWorkout, let currentSegment else { return }
        let calibratedLevel: Int
        switch activeWorkout.segments[currentSegment.index].effort {
        case .easy: calibratedLevel = easyLevel
        case .steady: calibratedLevel = steadyLevel
        case .tempo: calibratedLevel = tempoLevel
        }
        bike.setLevel(max(1, calibratedLevel - levelReduction))
    }

    private func formatTime(_ seconds: Double) -> String {
        let seconds = max(0, Int(ceil(seconds)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

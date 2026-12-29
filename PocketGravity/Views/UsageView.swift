import SwiftUI

/// Pure iOS 15 native Token Usage Dashboard (no iOS 16 Charts dependency).
struct UsageView: View {
    @ObservedObject private var tracker = UsageTracker.shared
    @State private var selectedDayKey: String? = nil
    @State private var showResetAlert = false

    private let kpiColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                todaySummarySection
                sevenDayChartSection
                modelBreakdownSection
                allTimeFooterCard
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
        .background(PGTheme.canvasBackground.ignoresSafeArea())
        .navigationTitle("用量统计")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { showResetAlert = true }) {
                    Image(systemName: "trash")
                        .foregroundColor(PGTheme.accentRose)
                }
                .disabled(tracker.totalAllTimeRequests == 0 && tracker.sessionTokens.totalTokens == 0)
            }
        }
        .alert("清空本地用量记录？", isPresented: $showResetAlert) {
            Button("清空", role: .destructive) {
                selectedDayKey = nil
                tracker.resetAllUsage()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅清除本机统计的 Token 账本，不会影响对话记录或 API Key。")
        }
    }

    // MARK: - Today KPI Cards

    private var todaySummarySection: some View {
        let today = tracker.todayRecord
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("今日消耗")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Spacer()
                Text(today.dayKey)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(PGTheme.secondaryText)
            }

            LazyVGrid(columns: kpiColumns, spacing: 10) {
                kpiCard(
                    title: "今日总计",
                    value: UsageTracker.formatTokenCount(today.totalTokens),
                    subtitle: "\(today.requests) 次请求",
                    icon: "bolt.fill",
                    accent: PGTheme.accentIndigo
                )
                kpiCard(
                    title: "本次启动会话",
                    value: UsageTracker.formatTokenCount(tracker.sessionTokens.totalTokens),
                    subtitle: "含推理 \(UsageTracker.formatTokenCount(tracker.sessionTokens.reasoningTokens))",
                    icon: "sparkles",
                    accent: PGTheme.accentCyan
                )
                kpiCard(
                    title: "今日输入 (In)",
                    value: UsageTracker.formatTokenCount(today.inputTokens),
                    subtitle: "Prompt + 上下文",
                    icon: "arrow.down.circle.fill",
                    accent: PGTheme.accentEmerald
                )
                kpiCard(
                    title: "今日输出 (Out)",
                    value: UsageTracker.formatTokenCount(today.outputTokens),
                    subtitle: today.reasoningTokens > 0
                        ? "含思考 \(UsageTracker.formatTokenCount(today.reasoningTokens))"
                        : "模型回复与工具调用",
                    icon: "arrow.up.circle.fill",
                    accent: PGTheme.accentAmber
                )
            }
        }
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(accent)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(PGTheme.secondaryText)
                Spacer()
            }

            Text(value)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .foregroundColor(PGTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundColor(PGTheme.secondaryText)
                .lineLimit(1)
        }
        .padding(12)
        .background(PGTheme.cardBackground)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PGTheme.subtleBorder, lineWidth: 1)
        )
    }

    // MARK: - Native 7-Day Bar Chart (iOS 15 Safe)

    private var sevenDayChartSection: some View {
        let days = tracker.last7Days
        let maxTokens = max(1, days.map { $0.totalTokens }.max() ?? 1)
        let inspected = days.first(where: { $0.dayKey == selectedDayKey }) ?? days.last

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("近 7 日 Token 趋势")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Spacer()
                if let focus = inspected {
                    Text("\(shortDayLabel(focus.dayKey)) · \(UsageTracker.formatTokenCount(focus.totalTokens))")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(PGTheme.accentCyan)
                }
            }

            VStack(spacing: 10) {
                GeometryReader { geo in
                    let barMaxHeight = max(24, geo.size.height - 26)
                    HStack(alignment: .bottom, spacing: 8) {
                        ForEach(days) { day in
                            let ratio = CGFloat(day.totalTokens) / CGFloat(maxTokens)
                            let barHeight = day.totalTokens > 0 ? max(8, barMaxHeight * ratio) : 4
                            let isSelected = (selectedDayKey ?? days.last?.dayKey) == day.dayKey

                            Button(action: {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedDayKey = day.dayKey
                                }
                            }) {
                                VStack(spacing: 6) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(
                                            day.totalTokens == 0
                                                ? AnyShapeStyle(PGTheme.elevatedSurface)
                                                : (isSelected ? AnyShapeStyle(PGTheme.brandGradient) : AnyShapeStyle(PGTheme.accentIndigo.opacity(0.45)))
                                        )
                                        .frame(height: barHeight)

                                    Text(shortDayLabel(day.dayKey))
                                        .font(.system(size: 10, weight: isSelected ? .bold : .regular, design: .monospaced))
                                        .foregroundColor(isSelected ? PGTheme.primaryText : PGTheme.secondaryText)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 150)

                if let focus = inspected {
                    HStack(spacing: 12) {
                        statChip(label: "输入", value: UsageTracker.formatTokenCount(focus.inputTokens), color: PGTheme.accentEmerald)
                        statChip(label: "输出", value: UsageTracker.formatTokenCount(focus.outputTokens), color: PGTheme.accentAmber)
                        statChip(label: "思考", value: UsageTracker.formatTokenCount(focus.reasoningTokens), color: PGTheme.accentIndigo)
                        Spacer()
                        Text("\(focus.requests) 次")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(14)
            .background(PGTheme.cardBackground)
            .cornerRadius(14)
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(PGTheme.subtleBorder, lineWidth: 1)
            )
        }
    }

    private func statChip(label: String, value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(label) \(value)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(PGTheme.secondaryText)
        }
    }

    private func shortDayLabel(_ dayKey: String) -> String {
        // yyyy-MM-dd -> MM/dd
        let parts = dayKey.split(separator: "-")
        if parts.count == 3 {
            return "\(parts[1])/\(parts[2])"
        }
        return dayKey
    }

    // MARK: - Per-Model Breakdown

    private var modelBreakdownSection: some View {
        let models = tracker.modelRecords
        let maxModelTokens = max(1, models.map { $0.totalTokens }.max() ?? 1)

        return VStack(alignment: .leading, spacing: 10) {
            Text("按模型分布")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(PGTheme.secondaryText)

            if models.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.title3)
                        .foregroundColor(PGTheme.secondaryText)
                    Text("尚无 Token 用量记录")
                        .font(.subheadline)
                        .foregroundColor(PGTheme.secondaryText)
                    Text("通过 Responses API 完成对话后，系统将自动统计各模型的输入、输出与思考 Token。")
                        .font(.caption)
                        .foregroundColor(PGTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 22)
                .padding(.horizontal, 14)
                .background(PGTheme.cardBackground)
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(PGTheme.subtleBorder, lineWidth: 1)
                )
            } else {
                VStack(spacing: 12) {
                    ForEach(models) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.model)
                                    .font(.system(size: 13.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(PGTheme.primaryText)
                                    .lineLimit(1)
                                Spacer()
                                Text(UsageTracker.formatTokenCount(item.totalTokens))
                                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                                    .foregroundColor(PGTheme.accentIndigo)
                            }

                            GeometryReader { geo in
                                let width = max(6, geo.size.width * (CGFloat(item.totalTokens) / CGFloat(maxModelTokens)))
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(PGTheme.elevatedSurface)
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(PGTheme.brandGradient)
                                        .frame(width: width)
                                }
                            }
                            .frame(height: 6)

                            HStack(spacing: 10) {
                                Text("入 \(UsageTracker.formatTokenCount(item.inputTokens))")
                                Text("出 \(UsageTracker.formatTokenCount(item.outputTokens))")
                                if item.reasoningTokens > 0 {
                                    Text("思 \(UsageTracker.formatTokenCount(item.reasoningTokens))")
                                        .foregroundColor(PGTheme.accentCyan)
                                }
                                Spacer()
                                Text("\(item.requests) 次请求")
                            }
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(PGTheme.secondaryText)
                        }
                        if item.id != models.last?.id {
                            Divider()
                        }
                    }
                }
                .padding(14)
                .background(PGTheme.cardBackground)
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(PGTheme.subtleBorder, lineWidth: 1)
                )
            }
        }
    }

    // MARK: - All-Time Footer

    private var allTimeFooterCard: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("近 60 天累计")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(PGTheme.secondaryText)
                Text("数据保存在本机应用目录，不上传云端")
                    .font(.caption2)
                    .foregroundColor(PGTheme.secondaryText)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(UsageTracker.formatTokenCount(tracker.totalAllTimeTokens)) tokens")
                    .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                    .foregroundColor(PGTheme.primaryText)
                Text("共 \(tracker.totalAllTimeRequests) 次请求")
                    .font(.caption2)
                    .foregroundColor(PGTheme.secondaryText)
            }
        }
        .padding(12)
        .background(PGTheme.cardBackground)
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(PGTheme.subtleBorder, lineWidth: 1)
        )
    }
}

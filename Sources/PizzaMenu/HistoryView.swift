// SPDX-License-Identifier: MPL-2.0
import SwiftUI
import Foundation
import PizzaCore

struct HistoryView: View {
    @ObservedObject var m: Model

    private var hasData: Bool {
        m.history.detailCount > 0 || !m.history.days.isEmpty
    }

    @ViewState private var interval=PlotWindow.day
    @ViewState private var mode=PlotMode.level
    @ViewState private var selected:HistorySummary?
    @ViewState private var allDays=false
    @ViewState private var pendingDay:HistorySummary?

    private var header:some View {
        HStack(spacing:12) {
            Text(tr("배터리 기록")).font(.system(size:16,weight:.bold))
            Circle().fill(m.recording ? Color.green:Color.secondary).frame(width:7,height:7)
            Text(m.recording ? tr("기록 중"):tr("기록 꺼짐")).foregroundStyle(.secondary)
            Toggle(tr("배터리 기록"),isOn:Binding(get:{m.recording},set:{m.setRecording($0)}))
                .labelsHidden().toggleStyle(.switch).disabled(m.historyBusy)
                .help(PanelNotice.diagnostics.summary)
                .accessibilityHint(PanelNotice.diagnostics.summary)
            Spacer()
            PeriodChoice(window:$interval).frame(width:248)
        }.padding(.horizontal,6)
    }
    private var graph:some View {
        VStack(spacing:10) {
            HStack {
                PizzaSegments(title:tr("그래프"),values:PlotMode.allCases,selected:$mode){PizzaLanguage.current.label($0.rawValue)}.frame(width:322)
                Spacer()
                if let last=m.history.points.last {
                    Text(tr("최근 ")+interval.title+tr("  ·  마지막 측정 ")+last.registryUpdatedAt.pizzaFormatted(date:.omitted,time:.shortened))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if m.history.points.isEmpty {
                VStack(spacing:7) {
                    Image(systemName:"chart.xyaxis.line").font(.title2).foregroundStyle(.secondary)
                    Text(m.recording ? tr("새 측정값을 기다리고 있습니다"):tr("최근 기록이 없습니다")).font(.headline)
                    Text(m.recording ? tr("측정값이 쌓이면 그래프가 표시됩니다.") : tr("기록을 켜면 전력과 잔량, 온도 변화를 이 Mac에 저장합니다.")).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                PowerChart(m:m,layout:.history(mode),window:$interval)
            }
        }.padding(.horizontal,16).padding(.vertical,11).pizzaSurface()
    }
    private var lastDay:some View {
        VStack(spacing:10) {
            HStack {
                Text(tr("지난 24시간")).font(.headline)
                Spacer()
                Button(tr("요약 더 보기  〉")){ selected=m.history.last24Hours }.buttonStyle(.plain).foregroundStyle(.blue)
            }
            totals(m.history.last24Hours)
        }.padding(.horizontal,7)
    }
    private func table(_ days:[HistorySummary])->some View {
        VStack(spacing:0) {
            dayRow([tr("날짜"),tr("관측 시간"),tr("외부 전원"),tr("충전 시간"),tr("80% 초과"),tr("최고 온도")],header:true)
                .font(.callout).foregroundStyle(.secondary)
            if days.isEmpty {
                Divider()
                Text(tr("저장된 일별 요약이 없습니다.")).frame(height:54).foregroundStyle(.secondary)
            } else {
                ForEach(days) { day in
                    Divider()
                    Button { if allDays { pendingDay=day; allDays=false } else { selected=day } } label: {
                        dayRow([dayTitle(day),observed(day,day.observedSeconds),observed(day,day.acSeconds),
                                observed(day,day.chargingSeconds),observed(day,day.above80Seconds),peak(day)])
                    }.buttonStyle(.plain)
                }
            }
        }.padding(.horizontal,16).padding(.vertical,3).pizzaSurface()
    }
    private func dayTitle(_ day:HistorySummary)->String {
        if Calendar.current.isDateInToday(day.date) { return tr("오늘") }
        if Calendar.current.isDateInYesterday(day.date) { return tr("어제") }
        return day.date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(PizzaLanguage.displayLocale))
    }
    private func observed(_ day:HistorySummary,_ seconds:Double)->String {
        day.observedSeconds>0 ? duration(seconds):"—"
    }
    private func dayRow(_ fields:[String],header:Bool=false)->some View {
        HStack(spacing:4) {
            ForEach(0..<6,id:\.self){ i in
                Text(fields[i]).frame(maxWidth:.infinity,alignment:i==0 ? .leading:.center)
            }
            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.secondary).opacity(header ? 0:1)
        }.font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75).frame(height:30).contentShape(Rectangle())
    }
    private var actions:some View {
        HStack(spacing:9) {
            Text(PanelNotice.retention.summary).font(.callout).foregroundStyle(.secondary)
                .minimumScaleFactor(0.85).help(PanelNotice.retention.detail)
                .accessibilityLabel(PanelNotice.retention.detail)
            Spacer()
            if m.historyBusy { ProgressView().controlSize(.small) }
            Button(tr("일별 요약")){ allDays=true }.disabled(m.history.days.isEmpty)
            Button(tr("CSV 내보내기")){ m.exportHistory() }.foregroundStyle(.blue).disabled(!hasData || m.historyBusy)
            Button(tr("기록 삭제"),role:.destructive){ m.confirmClearHistory() }.foregroundStyle(.red)
                .disabled(m.historyBusy || (!hasData && m.historyMessage.isEmpty))
        }.pizzaButton().lineLimit(1)
    }

    private func summary(_ day:HistorySummary)->some View {
        VStack(alignment:.leading,spacing:18) {
            HStack {
                Text(day.date==m.history.last24Hours.date ? tr("지난 24시간") : day.date.pizzaFormatted(date:.long,time:.omitted))
                    .font(.title3.bold())
                Spacer()
                Button(tr("닫기")){ selected=nil }.keyboardShortcut(.cancelAction)
            }
            totals(day)
            Divider()
            HStack {
                metric(tr("외부 전원 0 mA"),day.idleACSeconds.map(duration) ?? "—")
                metric(tr("충전 시간"),observed(day,day.chargingSeconds))
                metric("60~69%",day.inSixtiesSeconds.map(duration) ?? "—")
                metric(tr("배터리 사용"),observed(day,day.batterySeconds))
            }
            Text(PanelNotice.lastFullCharge(day.date == m.history.last24Hours.date ? m.lastFull : day.lastFullAt)).foregroundStyle(.secondary)
        }.padding(22).frame(width:540)
    }
    var body:some View {
        VStack(spacing:6) {
            VStack(alignment:.leading,spacing:3) {
                header.frame(height:29)
                Text(PanelNotice.diagnostics.summary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true).padding(.horizontal,6)
                    .help(PanelNotice.diagnostics.detail)
                    .accessibilityHint(PanelNotice.diagnostics.detail)
            }
            graph.frame(minHeight:148,maxHeight:.infinity)
            lastDay
            table(Array(m.history.days.suffix(2).reversed()))
            actions.frame(height:28)
        }
        .sheet(isPresented:$allDays,onDismiss:{ selected=pendingDay;pendingDay=nil }) {
            VStack(spacing:15) {
                HStack {
                    Text(tr("일별 요약")).font(.title3.bold())
                    Spacer()
                    Button(tr("닫기")){allDays=false}.keyboardShortcut(.cancelAction)
                }
                ScrollView { table(Array(m.history.days.reversed())) }
            }.padding(20).frame(width:660,height:445)
        }
        .sheet(item:$selected) { day in summary(day) }
    }
    private func totals(_ summary: HistorySummary) -> some View {
        HStack(spacing: 6) {
            metric(tr("관측 시간"), summary.observedSeconds > 0 ? duration(summary.observedSeconds) : "—")
            metric(tr("외부 전원"), summary.observedSeconds > 0 ? duration(summary.acSeconds) : "—")
            metric(tr("80% 초과"), summary.observedSeconds > 0 ? duration(summary.above80Seconds) : "—")
            metric(tr("최고 온도"), peak(summary))
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size:16,weight:.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func duration(_ seconds: Double) -> String {
        if seconds <= 0 { return tr("0분") }
        if seconds < 60 { return tr("1분 미만") }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return tr("\(minutes)분") }
        if minutes % 60 == 0 { return tr("\(minutes / 60)시간") }
        return tr("\(minutes / 60)시간 \(minutes % 60)분")
    }

    private func peak(_ summary: HistorySummary) -> String {
        guard let value = summary.maxTemperatureC else { return "—" }
        return (summary.maxTemperatureIsEstimate ? tr("추정 ") : "") + String(format: "%.1f °C", value)
    }
}


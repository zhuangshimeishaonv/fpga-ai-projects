classdef RealtimeChannelDashboardApp < handle
    %REALTIMECHANNELDASHBOARDAPP Time-windowed live DE1-SoC channel viewer.

    properties (Access = private)
        UIFigure
        DurationField
        IntervalDropDown
        StartButton
        StopButton
        StatusLabel
        MetricsLabel
        CirAxes
        PdpAxes
        FrequencyAxes
        HeatmapAxes
        CirStem
        PdpStem
        FrequencyLine
        HeatmapImage
        Client
        UpdateTimer
        State (1,1) string = "idle"
        SessionInfo
        SessionClock
        NextActionSeconds (1,1) double = 0
        NextSnapshot (1,1) double = 0
        LastSequence (1,1) double = NaN
        DroppedFrames (1,1) double = 0
        ArrivalSeconds double = []
        HeatmapData double = NaN(41, 201)
        LastModelPollSeconds (1,1) double = -Inf
    end

    methods (Access = public)
        function app = RealtimeChannelDashboardApp(boardIp, localIp)
            if nargin < 1, boardIp = "192.168.10.2"; end
            if nargin < 2, localIp = "192.168.10.1"; end
            app.Client = De1SocChannelClient(boardIp, localIp, 5005);
            app.createComponents();
            app.UpdateTimer = timer("ExecutionMode", "fixedSpacing", ...
                "Period", 0.05, "BusyMode", "drop", ...
                "TimerFcn", @(~,~) app.timerTick());
            start(app.UpdateTimer);
            if nargout == 0
                clear app
            end
        end

        function delete(app)
            if ~isempty(app.UpdateTimer) && isvalid(app.UpdateTimer)
                stop(app.UpdateTimer);
                delete(app.UpdateTimer);
            end
            if ~isempty(app.Client)
                delete(app.Client);
            end
            if ~isempty(app.UIFigure) && isvalid(app.UIFigure)
                app.UIFigure.CloseRequestFcn = [];
                delete(app.UIFigure);
            end
        end
    end

    methods (Access = private)
        function createComponents(app)
            app.UIFigure = uifigure("Name", ...
                "DE1-SoC UAV Channel — Real-Time Window", ...
                "Position", [80 60 1280 800], ...
                "CloseRequestFcn", @(~,~) delete(app));
            root = uigridlayout(app.UIFigure, [4 4]);
            root.RowHeight = {42, 28, "1x", "1x"};
            root.ColumnWidth = {150, 180, "1x", "1x"};
            root.Padding = [12 10 12 12];
            root.RowSpacing = 8;
            root.ColumnSpacing = 10;

            label = uilabel(root, "Text", "仿真时长 (s)", ...
                "HorizontalAlignment", "right");
            label.Layout.Row = 1; label.Layout.Column = 1;
            app.DurationField = uieditfield(root, "numeric", ...
                "Value", 5, "Limits", [1 20], ...
                "RoundFractionalValues", true);
            app.DurationField.Layout.Row = 1;
            app.DurationField.Layout.Column = 2;

            intervalLabel = uilabel(root, "Text", "更新间隔");
            intervalLabel.Layout.Row = 1;
            intervalLabel.Layout.Column = 3;
            app.IntervalDropDown = uidropdown(root, ...
                "Items", ["1.0 s", "0.5 s", "0.25 s"], ...
                "ItemsData", [1, 0.5, 0.25], "Value", 0.5);
            app.IntervalDropDown.Layout.Row = 1;
            app.IntervalDropDown.Layout.Column = 4;

            app.StartButton = uibutton(root, "Text", "生成并实时播放", ...
                "ButtonPushedFcn", @(~,~) app.startSession());
            app.StartButton.Layout.Row = 2;
            app.StartButton.Layout.Column = 1;
            app.StopButton = uibutton(root, "Text", "停止", ...
                "Enable", "off", ...
                "ButtonPushedFcn", @(~,~) app.stopSession("用户停止"));
            app.StopButton.Layout.Row = 2;
            app.StopButton.Layout.Column = 2;
            app.StatusLabel = uilabel(root, "Text", "空闲");
            app.StatusLabel.Layout.Row = 2;
            app.StatusLabel.Layout.Column = 3;
            app.MetricsLabel = uilabel(root, "Text", "帧 0/0");
            app.MetricsLabel.Layout.Row = 2;
            app.MetricsLabel.Layout.Column = 4;

            app.CirAxes = uiaxes(root);
            app.CirAxes.Layout.Row = 3; app.CirAxes.Layout.Column = [1 2];
            title(app.CirAxes, "CIR 幅度");
            xlabel(app.CirAxes, "时延 (\mus)");
            ylabel(app.CirAxes, "|H|"); grid(app.CirAxes, "on");
            app.CirStem = stem(app.CirAxes, NaN, NaN, "filled");

            app.PdpAxes = uiaxes(root);
            app.PdpAxes.Layout.Row = 3; app.PdpAxes.Layout.Column = [3 4];
            title(app.PdpAxes, "PDP");
            xlabel(app.PdpAxes, "时延 (\mus)");
            ylabel(app.PdpAxes, "相对功率 (dB)"); grid(app.PdpAxes, "on");
            ylim(app.PdpAxes, [-100 5]);
            app.PdpStem = stem(app.PdpAxes, NaN, NaN, "filled");

            app.FrequencyAxes = uiaxes(root);
            app.FrequencyAxes.Layout.Row = 4;
            app.FrequencyAxes.Layout.Column = [1 2];
            title(app.FrequencyAxes, "频率响应");
            xlabel(app.FrequencyAxes, "频率 (MHz)");
            ylabel(app.FrequencyAxes, "幅度 (dB)");
            grid(app.FrequencyAxes, "on");
            app.FrequencyLine = plot(app.FrequencyAxes, NaN, NaN, ...
                "LineWidth", 1.4);

            app.HeatmapAxes = uiaxes(root);
            app.HeatmapAxes.Layout.Row = 4;
            app.HeatmapAxes.Layout.Column = [3 4];
            title(app.HeatmapAxes, "时变 PDP 热图");
            xlabel(app.HeatmapAxes, "时延 (\mus)");
            ylabel(app.HeatmapAxes, "仿真时间 (s)");
            app.HeatmapImage = imagesc(app.HeatmapAxes, [0 4], [0 20], ...
                app.HeatmapData);
            app.HeatmapAxes.YDir = "normal";
            clim(app.HeatmapAxes, [-80 0]);
            colorbar(app.HeatmapAxes);
        end

        function startSession(app)
            app.StartButton.Enable = "off";
            app.StopButton.Enable = "on";
            app.StatusLabel.Text = "连接板卡...";
            drawnow;
            try
                app.Client.connect();
                app.Client.ping();
                duration = app.DurationField.Value;
                interval = app.IntervalDropDown.Value;
                app.SessionInfo = app.Client.queueTimeWindow(duration, interval);
                app.SessionClock = tic;
                app.State = "preparing";
                app.LastModelPollSeconds = -Inf;
                app.StatusLabel.Text = "板端正在生成时变 H/D...";
                app.MetricsLabel.Text = sprintf("准备 %d 帧", ...
                    app.SessionInfo.frameCount);
            catch exception
                app.failSession(exception);
            end
        end

        function timerTick(app)
            if app.State == "idle" || isempty(app.SessionClock)
                return
            end
            elapsed = toc(app.SessionClock);
            try
                if app.State == "preparing"
                    if elapsed - app.LastModelPollSeconds < 0.5
                        return
                    end
                    app.LastModelPollSeconds = elapsed;
                    state = app.Client.getModelState();
                    app.StatusLabel.Text = sprintf("模型准备 %.1f s — %s", ...
                        elapsed, state);
                    if state == "MODEL_DONE"
                        app.beginStreaming(elapsed);
                    elseif state == "MODEL_ERROR"
                        error("RealtimeChannelDashboardApp:Model", ...
                            "Board model returned MODEL_ERROR.");
                    end
                elseif app.State == "streaming" && ...
                        elapsed >= app.NextActionSeconds
                    app.receiveNextFrame(elapsed);
                end
            catch exception
                app.failSession(exception);
            end
        end

        function beginStreaming(app, elapsed)
            app.State = "streaming";
            app.NextSnapshot = 0;
            app.NextActionSeconds = elapsed;
            app.LastSequence = NaN;
            app.DroppedFrames = 0;
            app.ArrivalSeconds = [];
            app.HeatmapData(:) = NaN;
            app.StatusLabel.Text = "实时输出开始";
        end

        function receiveNextFrame(app, elapsed)
            frame = app.Client.getHdFrame(app.NextSnapshot);
            app.ArrivalSeconds(end + 1) = elapsed;
            if ~isnan(app.LastSequence) && ...
                    double(frame.sequence) ~= app.LastSequence + 1
                app.DroppedFrames = app.DroppedFrames + ...
                    max(0, double(frame.sequence) - app.LastSequence - 1);
            end
            app.LastSequence = double(frame.sequence);
            app.updatePlots(frame);
            app.NextSnapshot = app.NextSnapshot + 1;
            app.NextActionSeconds = app.NextActionSeconds + ...
                app.SessionInfo.intervalSeconds;
            app.StatusLabel.Text = sprintf( ...
                "实时输出 t=%.3f s，序号=%u，模型=%08X", ...
                frame.simulationTimeSeconds, frame.sequence, frame.modelHash);
            app.MetricsLabel.Text = sprintf("帧 %d/%d，丢帧 %d", ...
                app.NextSnapshot, app.SessionInfo.frameCount, ...
                app.DroppedFrames);
            if app.NextSnapshot >= app.SessionInfo.frameCount
                app.stopSession("时间窗播放完成");
            end
        end

        function updatePlots(app, frame)
            valid = frame.delaySeconds > 0 & ...
                (real(frame.h) ~= 0 | imag(frame.h) ~= 0);
            h = frame.h(valid);
            delay = frame.delaySeconds(valid);
            magnitude = abs(h);
            delayUs = delay * 1e6;
            app.CirStem.XData = delayUs;
            app.CirStem.YData = magnitude;

            pdp = 20 * log10(max(magnitude, realmin));
            pdp = pdp - max(pdp, [], "omitnan");
            app.PdpStem.XData = delayUs;
            app.PdpStem.YData = pdp;

            frequency = linspace(-5e6, 5e6, 256);
            response = h.' * exp(-1i * 2 * pi * delay * frequency);
            responseDb = 20 * log10(max(abs(response), realmin));
            responseDb = responseDb - max(responseDb);
            app.FrequencyLine.XData = frequency / 1e6;
            app.FrequencyLine.YData = responseDb;

            row = double(frame.snapshot) + 1;
            bins = max(1, min(201, round(delayUs / 4 * 200) + 1));
            app.HeatmapData(row, :) = -100;
            for index = 1:numel(bins)
                app.HeatmapData(row, bins(index)) = max( ...
                    app.HeatmapData(row, bins(index)), pdp(index));
            end
            app.HeatmapImage.CData = app.HeatmapData;
            app.HeatmapImage.YData = [0, ...
                (double(frame.totalFrames) - 1) * ...
                app.SessionInfo.intervalSeconds];
            drawnow limitrate
        end

        function stopSession(app, reason)
            app.State = "idle";
            app.StatusLabel.Text = reason;
            app.StartButton.Enable = "on";
            app.StopButton.Enable = "off";
        end

        function failSession(app, exception)
            app.stopSession("失败: " + string(exception.message));
            warning("RealtimeChannelDashboardApp:Session", "%s", ...
                exception.getReport("basic", "hyperlinks", "off"));
        end
    end
end

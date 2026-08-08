classdef ChannelConvolutionEthApp < matlab.apps.AppBase

    properties (Access = public)
        UIFigure matlab.ui.Figure
        PortDropDown matlab.ui.control.DropDown
        BaudDropDown matlab.ui.control.DropDown
        ConnectButton matlab.ui.control.Button
        RefreshButton matlab.ui.control.Button
        SendConfigButton matlab.ui.control.Button
        ReceiveHdButton matlab.ui.control.Button
        ReceiveTrackButton matlab.ui.control.Button
        RunPsConvButton matlab.ui.control.Button
        RunPlConvButton matlab.ui.control.Button
        PlSelfTestButton matlab.ui.control.Button
        RunBenchmarkButton matlab.ui.control.Button
        EthConnectButton matlab.ui.control.Button
        EthPingButton matlab.ui.control.Button
        EthReceiveHdButton matlab.ui.control.Button
        EthReceiveClusterButton matlab.ui.control.Button
        EthRunPsConvButton matlab.ui.control.Button
        EthRunPlConvButton matlab.ui.control.Button
        EthStatusField matlab.ui.control.EditField
        LocalDemoButton matlab.ui.control.Button
        BuildElfButton matlab.ui.control.Button
        BuildHwButton matlab.ui.control.Button
        StatusField matlab.ui.control.EditField
        ModeField matlab.ui.control.EditField
        BerField matlab.ui.control.EditField
        ErrorCountField matlab.ui.control.NumericEditField
        BitCountField matlab.ui.control.NumericEditField
        PlMetricArea matlab.ui.control.TextArea
        LogArea matlab.ui.control.TextArea
        PrevPageButton matlab.ui.control.Button
        NextPageButton matlab.ui.control.Button
        PageField matlab.ui.control.EditField
        SpsField matlab.ui.control.NumericEditField
        FcField matlab.ui.control.NumericEditField
        RpField matlab.ui.control.NumericEditField
        LeField matlab.ui.control.NumericEditField
        SrField matlab.ui.control.NumericEditField
        RvField matlab.ui.control.NumericEditField
        TvField matlab.ui.control.NumericEditField
        TpField matlab.ui.control.NumericEditField
        ColsField matlab.ui.control.NumericEditField
        Nc0Field matlab.ui.control.NumericEditField
        TabGroup matlab.ui.container.TabGroup
        TimeFreqTab matlab.ui.container.Tab
        ChannelTab matlab.ui.container.Tab
        ClusterTab matlab.ui.container.Tab
        AcfTab matlab.ui.container.Tab
        ConvTab matlab.ui.container.Tab
        BenchmarkTab matlab.ui.container.Tab
        AnalogTab matlab.ui.container.Tab
        CirAxes matlab.ui.control.UIAxes
        FreqCurveAxes matlab.ui.control.UIAxes
        PdpAxes matlab.ui.control.UIAxes
        TrajectoryAxes matlab.ui.control.UIAxes
        MetricAxes matlab.ui.control.UIAxes
        SiAxes matlab.ui.control.UIAxes
        ClusterAxes matlab.ui.control.UIAxes
        ClusterStatsTable matlab.ui.control.Table
        AcfAxes matlab.ui.control.UIAxes
        WaveAxes matlab.ui.control.UIAxes
        LevelAxes matlab.ui.control.UIAxes
        TrigBenchAxes matlab.ui.control.UIAxes
        ConvBenchAxes matlab.ui.control.UIAxes
        SpeedupAxes matlab.ui.control.UIAxes
        BenchmarkTable matlab.ui.control.Table
        Adc0Axes matlab.ui.control.UIAxes
        Adc1Axes matlab.ui.control.UIAxes
        AnalogModeDropDown matlab.ui.control.DropDown
        DacAField matlab.ui.control.NumericEditField
        DacBField matlab.ui.control.NumericEditField
        AnalogStatusArea matlab.ui.control.TextArea
    end

    properties (Access = private)
        SerialObj
        UdpObj
        EthBoardIp string = "192.168.10.2"
        EthLocalIp string = "192.168.10.1"
        EthPort double = 5005
        EthSequence uint16 = uint16(0)
        EthMeta struct = struct()
        EthChannelReady logical = false
        ParseStage string = ""
        CurrentConvMode string = ""
        RxLog string = strings(0, 1)
        PendingLogCount double = 0
        LogFlushEvery double = 12
        LogTailLines double = 220
        OutputDir string = ""

        ConvX double = []
        ConvYReal double = []
        ConvYImag double = []
        ConvYIndex double = []
        ConvMeta struct = struct()
        PlStats struct = struct()
        SnapshotCount double = 0
        SamplesPerSnapshot double = 0
        SymbolsPerSnapshot double = 0
        TxLevel double = []
        RxNorm double = []
        TxBit logical = []
        RxBit logical = []
        LastPsConv struct = struct()
        LastPlConv struct = struct()
        BenchmarkData struct = struct()

        HReal double = []
        HImag double = []
        DMat double = []
        HMat double = []
        HdRows double = 0
        HdCols double = 0
        HdDataCount double = 0
        HdTargetCount double = 0
        Hf double = []
        HfDb double = []
        FreqOffsetHz double = []
        FreqRfHz double = []
        FreqSpanHz double = 100e6
        FreqPointCount double = 1001
        AcfValues double = []
        AcfLagFrames double = []
        AcfMean double = []
        AcfLagSeconds double = []
        AcfTimeSeconds double = []
        LastHdData struct = struct()

        RTrack double = []
        TTrack double = []
        TrackRows double = 0
        TrackDataCount double = 0
        TrackTargetCount double = 0
        LastTrackData struct = struct()

        ClusterScene struct = struct()
        ClusterSnapshotCount double = 0

        CurrentPage double = 1
        TotalPages double = 1
    end

    methods (Access = private)

        function refreshPorts(app)
            ports = serialportlist("available");
            if isempty(ports)
                ports = "NO_PORT";
            end
            app.PortDropDown.Items = cellstr(ports);
            if any(strcmpi(app.PortDropDown.Items, 'COM22'))
                app.PortDropDown.Value = 'COM22';
            elseif any(strcmpi(app.PortDropDown.Items, 'COM16'))
                app.PortDropDown.Value = 'COM16';
            else
                app.PortDropDown.Value = app.PortDropDown.Items{1};
            end
        end

        function appendLog(app, msg)
            msg = string(msg);
            msg = msg(:);
            app.RxLog = [app.RxLog; msg];
            app.PendingLogCount = app.PendingLogCount + numel(msg);
            forceFlush = any(startsWith(msg, "TX")) || ...
                    any(startsWith(msg, "[ETH]")) || any(contains(msg, "_READY")) || ...
                    any(contains(msg, "CONV_DEMO_END")) || any(contains(msg, "PL_CONV_DEMO_END")) || ...
                    any(contains(msg, "BENCH_END")) || ...
                    any(contains(msg, "PL_SELFTEST_END")) || ...
                    any(contains(msg, "ERROR")) || any(contains(msg, "done", "IgnoreCase", true));
            if app.PendingLogCount >= app.LogFlushEvery || forceFlush
                app.flushLogView();
            end
        end

        function flushLogView(app)
            if isempty(app.RxLog)
                app.LogArea.Value = {'Log'};
                app.PendingLogCount = 0;
                drawnow limitrate;
                return;
            end
            n = numel(app.RxLog);
            first = max(1, n - app.LogTailLines + 1);
            shown = app.RxLog(first:n);
            if first > 1
                shown = ["... full serial log is saved on receive completion"; shown];
            end
            app.LogArea.Value = cellstr(shown);
            app.PendingLogCount = 0;
            try
                scroll(app.LogArea, 'bottom');
            catch
            end
            drawnow limitrate;
        end

        function saveRxLog(app, filename)
            if nargin < 2 || strlength(string(filename)) == 0
                filename = app.outputFile('channel_convolution_last_rx.txt');
            end
            if isempty(app.RxLog)
                return;
            end
            fid = fopen(filename, 'w');
            if fid < 0
                app.StatusField.Value = "Failed to save RX log";
                return;
            end
            cleanupObj = onCleanup(@()fclose(fid));
            lines = cellstr(app.RxLog);
            fprintf(fid, '%s\n', lines{:});
            clear cleanupObj;
        end

        function filename = outputFile(app, name)
            if strlength(app.OutputDir) == 0
                app.OutputDir = app.resolveOutputDir("");
            end
            outDir = char(app.OutputDir);
            if ~exist(outDir, 'dir')
                mkdir(outDir);
            end
            filename = fullfile(outDir, char(string(name)));
        end

        function outDir = resolveOutputDir(~, appPath)
            desktopProject = fullfile(getenv('USERPROFILE'), 'Desktop', 'UAV Channel Simulator');
            if exist(desktopProject, 'dir')
                outDir = string(desktopProject);
                return;
            end
            appPath = char(string(appPath));
            if ~isempty(appPath) && exist(appPath, 'dir') && ...
                    ~contains(lower(appPath), [filesep 'windows' filesep 'system32'])
                outDir = string(appPath);
                return;
            end
            outDir = string(fullfile(getenv('USERPROFILE'), 'Documents', 'UAV Channel Simulator'));
        end

        function connectEthernetButtonPushed(app, ~)
            if ~isempty(app.UdpObj)
                try
                    configureCallback(app.UdpObj, "off");
                catch
                end
                delete(app.UdpObj);
                app.UdpObj = [];
                app.EthConnectButton.Text = "Connect Ethernet";
                app.EthStatusField.Value = "Ethernet disconnected";
                app.appendLog("[ETH] disconnected");
                return;
            end
            try
                app.UdpObj = udpport("datagram", "IPV4", ...
                    "LocalHost", char(app.EthLocalIp), ...
                    "LocalPort", app.EthPort, ...
                    "Timeout", 0.5);
            catch err
                app.appendLog("[ETH] LocalHost bind failed: " + string(err.message));
                app.UdpObj = udpport("datagram", "IPV4", ...
                    "LocalPort", app.EthPort, ...
                    "Timeout", 0.5);
            end
            app.UdpObj.OutputDatagramSize = 1472;
            app.EthConnectButton.Text = "Disconnect Ethernet";
            app.EthStatusField.Value = "UDP " + app.EthLocalIp + ":" + app.EthPort;
            app.appendLog("[ETH] connected: " + app.EthStatusField.Value);
        end

        function ensureEthernetConnected(app)
            if isempty(app.UdpObj)
                app.connectEthernetButtonPushed([]);
            end
        end

        function setEthernetBusy(app, busy)
            state = "on";
            if busy
                state = "off";
            end
            buttons = [app.EthPingButton, app.EthReceiveHdButton, ...
                app.EthReceiveClusterButton, app.EthRunPsConvButton, app.EthRunPlConvButton];
            for k = 1:numel(buttons)
                if ~isempty(buttons(k)) && isvalid(buttons(k))
                    buttons(k).Enable = state;
                end
            end
        end

        function pingEthernetButtonPushed(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                app.ethPing();
                app.EthStatusField.Value = "ETH ping OK";
            catch err
                app.EthStatusField.Value = "ETH ping failed";
                app.appendLog("[ETH] ping failed: " + string(err.message));
            end
            clear cleanupObj;
        end

        function ethPing(app)
            app.ensureEthernetConnected();
            flush(app.UdpObj);
            payload = uint8(char("PING"));
            app.appendLog("[ETH] TX PING -> " + app.EthBoardIp + ":" + app.EthPort);
            write(app.UdpObj, payload, "uint8", char(app.EthBoardIp), app.EthPort);
            t0 = tic;
            while toc(t0) < 2
                if app.datagramsAvailable(app.UdpObj) == 0
                    pause(0.01);
                    drawnow limitrate;
                    continue;
                end
                rx = app.readUdpPayload(app.UdpObj);
                if isequal(uint8(rx(:).'), payload)
                    app.appendLog("[ETH] RX PING ok");
                    return;
                end
            end
            error("No UDP PING echo from board");
        end

        function receiveHdEthernetButtonPushed(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                if ~app.waitForEthernetChannelReady(120)
                    error("Channel data is not ready. Wait until serial prints MAIN_LOOP_READY.");
                end
                app.ethPing();
                meta = app.ethRequestMeta();
                hRaw = app.ethRequestBinary("GET_H", 2);
                dRaw = app.ethRequestBinary("GET_D", 3);
                rows = double(meta.snapshots);
                cols = double(meta.paths);
                hFloats = reshape(double(typecast(uint8(hRaw), "single")), 2, []).';
                app.HReal = reshape(hFloats(:, 1), cols, rows).';
                app.HImag = reshape(hFloats(:, 2), cols, rows).';
                app.DMat = reshape(double(typecast(uint8(dRaw), "single")), cols, rows).';
                app.HdRows = rows;
                app.HdCols = cols;
                app.HdDataCount = rows * cols;
                app.HdTargetCount = rows * cols;
                app.finishHdReceive();
                app.EthStatusField.Value = sprintf("ETH H/D %dx%d", rows, cols);
            catch err
                app.EthStatusField.Value = "ETH H/D failed";
                app.appendLog("[ETH] Receive H/D failed: " + string(err.message));
            end
            clear cleanupObj;
        end

        function receiveClusterSceneEthernetButtonPushed(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                if ~app.waitForEthernetChannelReady(120)
                    error("Channel data is not ready. Wait until serial prints MAIN_LOOP_READY.");
                end
                app.ethPing();
                app.ethRequestMeta();
                raw = app.ethRequestBinary("GET_CLUSTER_SCENE", 6);
                app.applyClusterScene(raw);
                app.EthStatusField.Value = sprintf("ETH clusters %d frames", app.ClusterSnapshotCount);
            catch err
                app.EthStatusField.Value = "ETH clusters failed";
                app.appendLog("[ETH] Receive cluster scene failed: " + string(err.message));
            end
            clear cleanupObj;
        end

        function ok = waitForEthernetChannelReady(app, timeoutSec)
            if app.EthChannelReady
                ok = true;
                return;
            end
            app.EthStatusField.Value = "Waiting channel ready";
            app.appendLog("[ETH] waiting for MAIN_LOOP_READY before H/D receive");
            t0 = tic;
            lastNotice = -1;
            while toc(t0) < timeoutSec
                drawnow limitrate;
                pause(0.05);
                if app.EthChannelReady
                    app.EthStatusField.Value = "ETH channel ready";
                    app.appendLog("[ETH] channel data ready");
                    ok = true;
                    return;
                end
                notice = floor(toc(t0) / 10);
                if notice > lastNotice
                    lastNotice = notice;
                    app.appendLog(sprintf("[ETH] still waiting for channel data %.0f/%d s", toc(t0), timeoutSec));
                end
            end

            % If the UI missed the serial ready line, a successful GET_META is enough.
            try
                app.ethRequestMeta();
                app.EthChannelReady = true;
                app.EthStatusField.Value = "ETH channel ready";
                app.appendLog("[ETH] channel data ready via GET_META");
                ok = true;
            catch
                ok = false;
            end
        end

        function runPsConvEthernetButtonPushed(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                readyLine = app.triggerSerialConvAndWait('7', "ETH_PS_CONV_READY", 90, "PS");
                meta = app.parseEthConvReadyMeta(readyLine);
                app.appendLog(sprintf("[ETH] PS ready, request GET_PS_CONV y_len=%d sps=%d snapshots=%d", ...
                    meta.y_len, meta.sps, meta.snapshots));
                raw = app.ethRequestBinary("GET_PS_CONV", 4);
                app.applyEthernetConv(raw, meta, "PS");
            catch err
                app.EthStatusField.Value = "ETH PS conv failed";
                app.appendLog("[ETH] PS conv failed: " + string(err.message));
            end
            clear cleanupObj;
        end

        function runPlConvEthernetButtonPushed(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                app.ethPing();
                samplesPerSnapshot = 512;
                xLen = 41 * samplesPerSnapshot;
                x = 2 * app.makeConvDemoInput(xLen) - 1;
                q20 = int32(round(0.50 * 1048576 * x));
                chunkSamples = 300;
                for offset = 0:chunkSamples:(numel(q20) - 1)
                    count = min(chunkSamples, numel(q20) - offset);
                    body = [typecast(uint32(offset), "uint8"), ...
                        typecast(uint16(count), "uint8"), ...
                        reshape(typecast(q20(offset + (1:count)), ...
                        "uint8"), 1, [])];
                    app.ethControl(15, body);
                end
                app.appendLog(sprintf( ...
                    "[ETH] uploaded %d samples; starting DDR->PL->DDR DMA", ...
                    numel(q20)));
                app.ethControl(1, [uint8(1), uint8(0), ...
                    typecast(uint16(samplesPerSnapshot), "uint8")]);
                t0 = tic;
                status = struct("acceleratorStatus", uint32(0));
                while toc(t0) < 15
                    status = app.ethControl(6, uint8([]));
                    if bitget(status.acceleratorStatus, 9)
                        break;
                    end
                    if bitget(status.acceleratorStatus, 10)
                        error("PL DMA reported an overflow or protocol error.");
                    end
                    pause(0.02);
                    drawnow limitrate;
                end
                if ~bitget(status.acceleratorStatus, 9)
                    error("PL DDR convolution timed out.");
                end
                meta = struct("y_len", xLen, "snapshots", 41, ...
                    "x_len", xLen, "sps", samplesPerSnapshot, ...
                    "max_delay", 1023, "used_paths", 80);
                raw = app.ethRequestBinary("GET_PL_CONV", 5);
                app.applyEthernetConv(raw, meta, "PL");
            catch err
                app.EthStatusField.Value = "ETH PL conv failed";
                app.appendLog("[ETH] PL conv failed: " + string(err.message));
            end
            clear cleanupObj;
        end

        function startSelectedHardwareMode(app, ~)
            if string(app.AnalogModeDropDown.Value) == ...
                    "Digital 100 MS/s"
                app.runPlConvEthernetButtonPushed([]);
                return;
            end
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                app.ethControl(12, uint8([]));
                app.ethControl(1, [uint8(1), uint8(1), ...
                    typecast(uint16(512), "uint8")]);
                app.AnalogStatusArea.Value = {
                    'Analog loop running at 4 kS/s/channel'
                    'DAC-A -> ADC0 -> PL -> DAC-B -> ADC1'};
                app.EthStatusField.Value = "Analog loop running";
            catch err
                app.appendLog("[ETH] analog start failed: " + ...
                    string(err.message));
            end
            clear cleanupObj;
        end

        function stopHardwareMode(app, ~)
            try
                app.ethControl(1, [uint8(0), uint8(0), uint8([0 0])]);
                app.EthStatusField.Value = "Hardware mode stopped";
            catch err
                app.appendLog("[ETH] stop failed: " + string(err.message));
            end
        end

        function applyDacCalibration(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                app.ethControl(1, ...
                    [uint8(0), uint8(0), uint8([0 0])]);
                app.ethControl(11, [uint8(0), ...
                    typecast(uint16(app.DacAField.Value), "uint8")]);
                app.ethControl(11, [uint8(1), ...
                    typecast(uint16(app.DacBField.Value), "uint8")]);
                app.AnalogStatusArea.Value = {
                    sprintf('Calibration codes applied: A=%u B=%u', ...
                    uint16(app.DacAField.Value), ...
                    uint16(app.DacBField.Value))
                    'Loop stopped so the codes remain static'};
            catch err
                app.appendLog("[ETH] DAC calibration failed: " + ...
                    string(err.message));
            end
            clear cleanupObj;
        end

        function refreshAnalogCapture(app, ~)
            app.setEthernetBusy(true);
            cleanupObj = onCleanup(@()app.setEthernetBusy(false));
            try
                raw = app.ethRequestBinary("GET_ADC_SAMPLES", 7);
                if mod(numel(raw), 4) ~= 0
                    error("Malformed ADC capture payload.");
                end
                words = typecast(uint8(raw), "uint32");
                tagged = uint16(bitand(words, uint32(65535)));
                channel = bitand(bitshift(tagged, -12), uint16(7));
                code = double(bitand(tagged, uint16(4095)));
                index0 = find(channel == 0);
                index1 = find(channel == 1);
                plot(app.Adc0Axes, 0:numel(index0)-1, ...
                    code(index0), 'Color', [0.00 0.60 0.78], ...
                    'LineWidth', 1.0);
                plot(app.Adc1Axes, 0:numel(index1)-1, ...
                    code(index1), 'Color', [0.92 0.62 0.00], ...
                    'LineWidth', 1.0);
                grid(app.Adc0Axes, 'on');
                grid(app.Adc1Axes, 'on');
                ylim(app.Adc0Axes, [0 4095]);
                ylim(app.Adc1Axes, [0 4095]);
                status = app.ethControl(6, uint8([]));
                app.AnalogStatusArea.Value = {
                    sprintf('ADC0=%d ADC1=%d tagged samples', ...
                    numel(index0), numel(index1))
                    sprintf(['DMA output=%u, ADC drops=%u, ' ...
                    'output overruns=%u, DAC errors=%u'], ...
                    status.dmaOutputSamples, status.adcDrops, ...
                    status.outputOverruns, status.dacErrors)};
            catch err
                app.appendLog("[ETH] ADC capture failed: " + ...
                    string(err.message));
            end
            clear cleanupObj;
        end

        function status = ethControl(app, command, body)
            app.ensureEthernetConnected();
            app.EthSequence = app.EthSequence + 1;
            body = uint8(body(:).');
            packet = [uint8("UAVC"), typecast(uint16(1), "uint8"), ...
                typecast(uint16(command), "uint8"), ...
                typecast(app.EthSequence, "uint8"), ...
                typecast(uint16(numel(body)), "uint8"), ...
                typecast(app.crc32(body), "uint8"), body];
            flush(app.UdpObj);
            write(app.UdpObj, packet, "uint8", ...
                char(app.EthBoardIp), app.EthPort);
            t0 = tic;
            while toc(t0) < 3
                if app.datagramsAvailable(app.UdpObj) == 0
                    pause(0.002);
                    continue;
                end
                response = app.readUdpPayload(app.UdpObj);
                if numel(response) < 40 || ...
                        ~isequal(char(response(1:4).'), "UAVR")
                    continue;
                end
                version = typecast(response(5:6), "uint16");
                replyCommand = typecast(response(7:8), "uint16");
                sequence = typecast(response(9:10), "uint16");
                payloadBytes = double(typecast(response(11:12), "uint16"));
                replyCrc = typecast(response(13:16), "uint32");
                replyBody = response(17:end);
                if version ~= 1 || replyCommand ~= command || ...
                        sequence ~= app.EthSequence || ...
                        payloadBytes ~= numel(replyBody) || ...
                        app.crc32(replyBody) ~= replyCrc
                    continue;
                end
                words = typecast(uint8(replyBody), "uint32");
                status = struct("acceleratorStatus", words(1), ...
                    "sampleCount", words(2), ...
                    "adcFifoStatus", words(3), ...
                    "dacErrors", words(4), ...
                    "modelStatus", words(5), ...
                    "modelCycles", words(6));
                if numel(words) >= 10
                    status.adcCaptureSamples = words(7);
                    status.dmaOutputSamples = words(8);
                    status.outputOverruns = words(9);
                    status.adcDrops = words(10);
                end
                return;
            end
            error("No valid UAVC response for command %d.", command);
        end

        function readyLine = triggerSerialConvAndWait(app, cmd, doneMarker, timeoutSec, mode)
            if ~app.ensureSerial()
                error("Serial is required to trigger %s convolution before Ethernet transfer.", mode);
            end
            startIdx = numel(app.RxLog);
            app.ParseStage = "conv_wait";
            app.CurrentConvMode = string(mode);
            app.TabGroup.SelectedTab = app.ConvTab;
            app.StatusField.Value = "Running " + string(mode) + " convolution before Ethernet transfer";
            app.appendLog("[ETH] trigger " + string(mode) + " conv via serial CMD " + string(cmd));
            writeline(app.SerialObj, char(cmd));
            app.appendLog("TX CMD: " + string(cmd));
            [ok, readyLine] = app.waitForSerialMarkerSince(startIdx, doneMarker, timeoutSec);
            if ~ok
                error("%s convolution did not finish before timeout.", mode);
            end
            app.appendLog("[ETH] serial ready marker: " + readyLine);
        end

        function [ok, readyLine] = waitForSerialMarkerSince(app, startIdx, doneMarker, timeoutSec)
            ok = false;
            readyLine = "";
            t0 = tic;
            lastNotice = -1;
            while toc(t0) < timeoutSec
                drawnow limitrate;
                pause(0.05);
                newLines = app.RxLog((startIdx + 1):end);
                rxReadyPrefix = "RX: " + string(doneMarker);
                readyMask = startsWith(newLines, rxReadyPrefix);
                if any(readyMask)
                    readyLines = newLines(readyMask);
                    readyLine = readyLines(end);
                    ok = true;
                    return;
                end
                errMask = contains(newLines, "CONV_DEMO_ERROR") | ...
                    contains(newLines, "PL_CONV_DEMO_ERROR");
                if any(errMask)
                    errLines = newLines(errMask);
                    error("Board convolution error: %s", errLines(end));
                end
                notice = floor(toc(t0) / 5);
                if notice > lastNotice
                    lastNotice = notice;
                    app.appendLog(sprintf("[ETH] waiting for %s %.0f/%d s", doneMarker, toc(t0), timeoutSec));
                end
            end
        end

        function meta = parseEthConvReadyMeta(~, readyLine)
            meta = struct("y_len", 0, "snapshots", 0, "x_len", 0, "sps", 0, "max_delay", 0, "used_paths", 0);
            text = char(readyLine);
            fields = ["y_len", "snapshots", "x_len", "sps", "max_delay", "used_paths"];
            for k = 1:numel(fields)
                key = fields(k);
                tok = regexp(text, sprintf('%s=(\\d+)', char(key)), "tokens", "once");
                if ~isempty(tok)
                    meta.(key) = str2double(tok{1});
                end
            end
            if meta.sps <= 0
                meta.sps = 512;
            end
            if meta.snapshots <= 0 && meta.x_len > 0
                meta.snapshots = max(1, ceil(meta.x_len / meta.sps));
            end
            if meta.y_len <= 0
                meta.y_len = max(1, meta.snapshots * meta.sps);
            end
        end

        function yLen = parseEthConvReadyLength(app, readyLine)
            meta = app.parseEthConvReadyMeta(readyLine);
            yLen = meta.y_len;
        end

        function meta = ethRequestMeta(app)
            raw = app.ethRequestBinary("GET_META", 1);
            text = char(raw(:).');
            meta = struct("snapshots", 0, "paths", 0, "row_stride", 0, ...
                "h_bytes", 0, "d_bytes", 0, "ps_conv_len", 0, "pl_conv_len", 0, ...
                "cluster_scene_bytes", 0, "cluster_snapshots", 0, "cluster_records", 0);
            tokens = regexp(text, "(\w+)=([-\d\.]+)", "tokens");
            for k = 1:numel(tokens)
                key = tokens{k}{1};
                val = str2double(tokens{k}{2});
                if isfield(meta, key)
                    meta.(key) = val;
                end
            end
            app.EthMeta = meta;
        end

        function bytes = ethRequestBinary(app, command, expectedType)
            maxAttempts = 3;
            lastErr = [];
            for attempt = 1:maxAttempts
                try
                    bytes = app.ethRequestBinaryOnce(command, expectedType, attempt, maxAttempts);
                    return;
                catch err
                    lastErr = err;
                    app.appendLog(sprintf("[ETH] %s attempt %d/%d failed: %s", ...
                        char(command), attempt, maxAttempts, err.message));
                    pause(0.15);
                end
            end
            error("Ethernet receive failed after %d attempts for %s: %s", ...
                maxAttempts, char(command), lastErr.message);
        end

        function bytes = ethRequestBinaryOnce(app, command, expectedType, attempt, maxAttempts)
            app.ensureEthernetConnected();
            flush(app.UdpObj);
            app.appendLog(sprintf("[ETH] TX %s attempt %d/%d", char(command), attempt, maxAttempts));
            write(app.UdpObj, uint8(char(command)), "uint8", char(app.EthBoardIp), app.EthPort);
            chunks = containers.Map("KeyType", "char", "ValueType", "any");
            totalPackets = NaN;
            session = NaN;
            lastProgress = -1;
            rxDatagrams = 0;
            shortPackets = 0;
            badMagicPackets = 0;
            otherTypePackets = 0;
            firstOtherType = NaN;
            firstPayloadLen = 0;
            firstSeq = NaN;
            t0 = tic;
            while toc(t0) < 35
                if app.datagramsAvailable(app.UdpObj) == 0
                    pause(0.005);
                    drawnow limitrate;
                    if ~isnan(totalPackets)
                        progressMark = floor(toc(t0));
                        if progressMark >= lastProgress + 5
                            lastProgress = progressMark;
                            app.appendLog(sprintf("[ETH] RX %s progress: %d/%d packets", ...
                                char(command), chunks.Count, totalPackets));
                        end
                    end
                    continue;
                end
                payload = app.readUdpPayload(app.UdpObj);
                rxDatagrams = rxDatagrams + 1;
                if firstPayloadLen == 0
                    firstPayloadLen = numel(payload);
                end
                if numel(payload) < 32
                    shortPackets = shortPackets + 1;
                    continue;
                end
                hdr = app.parseEthHeader(payload(1:32));
                if hdr.magic ~= hex2dec("43485445")
                    badMagicPackets = badMagicPackets + 1;
                    continue;
                end
                data = payload((hdr.header_len + 1):end);
                if hdr.type == hex2dec("EEEE")
                    error("Ethernet command failed: %s", char(data(:).'));
                end
                if hdr.type ~= expectedType
                    otherTypePackets = otherTypePackets + 1;
                    if isnan(firstOtherType)
                        firstOtherType = hdr.type;
                    end
                    continue;
                end
                if isnan(session)
                    session = hdr.session_id;
                    totalPackets = hdr.total_packets;
                    firstSeq = hdr.seq;
                    app.appendLog(sprintf("[ETH] RX %s session=%u first_seq=%u total=%u", ...
                        char(command), session, hdr.seq, totalPackets));
                    if hdr.seq > max(8, floor(totalPackets / 4))
                        error("Ethernet receive joined late: %s first_seq=%u total=%u", ...
                            char(command), hdr.seq, totalPackets);
                    end
                elseif hdr.session_id ~= session
                    continue;
                end
                if app.crc32(data) ~= hdr.crc32
                    error("Ethernet CRC mismatch seq=%d", hdr.seq);
                end
                chunks(sprintf("%u", hdr.seq)) = struct("offset", hdr.byte_offset, "data", data);
                if chunks.Count >= totalPackets
                    break;
                end
            end
            if isnan(totalPackets) || chunks.Count < totalPackets
                error("Ethernet receive timeout: %s got %d/%g packets, first_seq=%g rx_datagrams=%d first_len=%d short=%d bad_magic=%d other_type=%d first_other_type=%g", ...
                    char(command), chunks.Count, totalPackets, firstSeq, rxDatagrams, firstPayloadLen, ...
                    shortPackets, badMagicPackets, otherTypePackets, firstOtherType);
            end
            keys = chunks.keys;
            offsets = zeros(1, numel(keys));
            totalBytes = 0;
            for k = 1:numel(keys)
                item = chunks(keys{k});
                offsets(k) = item.offset;
                totalBytes = max(totalBytes, double(item.offset) + numel(item.data));
            end
            [~, order] = sort(offsets);
            bytes = zeros(totalBytes, 1, "uint8");
            for idx = order
                item = chunks(keys{idx});
                first = double(item.offset) + 1;
                bytes(first:first + numel(item.data) - 1) = item.data(:);
            end
            app.appendLog(sprintf("[ETH] RX %s: %d bytes in %d packets", char(command), numel(bytes), totalPackets));
        end

        function applyEthernetConv(app, raw, yLen, mode)
            if mod(numel(raw), 8) ~= 0
                error("Ethernet %s conv byte count %d is not aligned to complex float32 samples.", mode, numel(raw));
            end
            readyMeta = struct();
            if isstruct(yLen)
                readyMeta = yLen;
                yLen = app.getStructValue(readyMeta, 'y_len', 0);
            end
            vals = reshape(double(typecast(uint8(raw), "single")), 2, []).';
            if yLen <= 0
                yLen = size(vals, 1);
            end
            if yLen > size(vals, 1)
                error("Ethernet %s conv length %d exceeds received samples %d.", mode, yLen, size(vals, 1));
            end
            y = complex(vals(1:yLen, 1), vals(1:yLen, 2));
            previous = struct();
            if string(mode) == "PL" && ~isempty(fieldnames(app.LastPlConv))
                previous = app.LastPlConv;
            elseif string(mode) == "PS" && ~isempty(fieldnames(app.LastPsConv))
                previous = app.LastPsConv;
            end
            x = [];
            yIndex = (0:numel(y)-1).';
            meta = struct("source", "ethernet", "y_len", numel(y));
            if ~isempty(fieldnames(readyMeta))
                names = fieldnames(readyMeta);
                for k = 1:numel(names)
                    meta.(names{k}) = readyMeta.(names{k});
                end
                meta.source = "ethernet";
                meta.y_len = numel(y);
            end
            plStats = struct();
            txLevel = [];
            rxNorm = [];
            txBit = [];
            rxBit = [];
            metrics = struct("ber", NaN, "errCount", 0, "bitCount", 0);
            if ~isempty(fieldnames(previous))
                if isfield(previous, "x"), x = previous.x; end
                if isfield(previous, "yIndex") && numel(previous.yIndex) == numel(y)
                    yIndex = previous.yIndex;
                end
                if isempty(fieldnames(readyMeta)) && isfield(previous, "meta")
                    meta = previous.meta;
                    meta.source = "ethernet";
                    meta.y_len = numel(y);
                end
                if isfield(previous, "plStats"), plStats = previous.plStats; end
                if isfield(previous, "txLevel"), txLevel = previous.txLevel; end
                if isfield(previous, "rxNorm"), rxNorm = previous.rxNorm; end
                if isfield(previous, "txBit"), txBit = previous.txBit; end
                if isfield(previous, "rxBit"), rxBit = previous.rxBit; end
                if isfield(previous, "metrics"), metrics = previous.metrics; end
            end
            if isempty(x) && isfield(meta, 'x_len') && meta.x_len > 0
                x = app.makeConvDemoInput(meta.x_len);
            end
            result = struct("mode", string(mode), "x", [], ...
                "y", y, "yIndex", yIndex, ...
                "meta", meta, ...
                "plStats", plStats, "txLevel", txLevel, "rxNorm", rxNorm, ...
                "txBit", txBit, "rxBit", rxBit, ...
                "metrics", metrics);
            result.x = x;
            if string(mode) == "PL"
                app.LastPlConv = result;
            else
                app.LastPsConv = result;
            end
            app.ConvX = x(:);
            app.ConvYReal = real(y(:));
            app.ConvYImag = imag(y(:));
            app.ConvYIndex = yIndex;
            app.CurrentConvMode = string(mode);
            app.ConvMeta = meta;
            samplesPerSnapshot = app.getStructValue(meta, 'sps', 0);
            if samplesPerSnapshot <= 0 && isfield(meta, 'x_len') && isfield(meta, 'snapshots') && meta.snapshots > 0
                samplesPerSnapshot = max(1, round(meta.x_len / meta.snapshots));
            end
            if samplesPerSnapshot <= 0
                samplesPerSnapshot = max(1, floor(max(1, numel(x)) / max(1, app.SnapshotCount)));
            end
            app.SamplesPerSnapshot = max(1, round(samplesPerSnapshot));
            app.SnapshotCount = max(1, app.getStructValue(meta, 'snapshots', ceil(max(1, numel(x)) / app.SamplesPerSnapshot)));
            app.SymbolsPerSnapshot = max(1, floor(app.SamplesPerSnapshot / max(1, round(app.SpsField.Value))));
            app.TotalPages = app.SnapshotCount;
            app.CurrentPage = 1;
            app.updatePageField();
            app.compareLastPsPl();
            if ~isempty(app.ConvX)
                metrics = app.demodulateCurrentResult();
                result.metrics = metrics;
                if string(mode) == "PL"
                    app.LastPlConv = result;
                else
                    app.LastPsConv = result;
                end
            else
                app.renderConvolutionPage();
            end
            app.TabGroup.SelectedTab = app.ConvTab;
            app.EthStatusField.Value = sprintf("ETH %s conv %d samples", mode, numel(y));
            app.appendLog(sprintf("[ETH] plotted %s conv: %d complex samples", mode, numel(y)));
        end

        function applyClusterScene(app, raw)
            scene = ChannelConvolutionEthApp.decodeClusterScenePayload(raw);
            app.ClusterScene = scene;
            app.ClusterSnapshotCount = height(scene.Snapshots);
            ClusterScene = scene;
            save(app.outputFile('channel_cluster_scene_last.mat'), 'ClusterScene');
            app.TabGroup.SelectedTab = app.ClusterTab;
            app.TotalPages = max(1, app.ClusterSnapshotCount);
            app.CurrentPage = 1;
            app.renderAllPages();
            app.appendLog(sprintf("[ETH] cluster scene: %d frames, %d records", ...
                app.ClusterSnapshotCount, height(scene.Clusters)));
        end

        function x = makeConvDemoInput(app, xLen)
            sps = max(1, round(app.SpsField.Value));
            numSymbols = ceil(double(xLen) / sps);
            bits = zeros(numSymbols, 1);
            lfsr = uint16(hex2dec('A5'));
            for k = 1:numSymbols
                bits(k) = double(bitand(lfsr, 1));
                feedback = bitxor(bitxor(bitget(lfsr, 1), bitget(lfsr, 3)), ...
                    bitxor(bitget(lfsr, 4), bitget(lfsr, 5)));
                lfsr = bitor(bitshift(lfsr, -1), bitshift(uint16(feedback), 7));
            end
            x = repelem(bits, sps);
            x = x(1:double(xLen));
        end

        function n = datagramsAvailable(~, src)
            if isprop(src, "NumDatagramsAvailable")
                n = double(src.NumDatagramsAvailable);
                if ~isscalar(n)
                    n = sum(n);
                end
            elseif isprop(src, "NumBytesAvailable") && any(src.NumBytesAvailable > 0)
                n = 1;
            else
                n = 0;
            end
        end

        function payload = readUdpPayload(~, src)
            payload = uint8([]);
            d = read(src, 1, "uint8");
            if isempty(d)
                return;
            end
            if isobject(d) && isprop(d, "Data")
                payload = uint8(d(1).Data);
            elseif istable(d) && any(strcmp(d.Properties.VariableNames, "Data"))
                dataValue = d.Data(1);
                if iscell(dataValue)
                    payload = uint8(dataValue{1});
                else
                    payload = uint8(dataValue);
                end
            else
                payload = uint8(d);
            end
        end

        function hdr = parseEthHeader(~, b)
            b = uint8(b(:));
            hdr = struct();
            hdr.magic = double(typecast(b(1:4), "uint32"));
            hdr.version = double(typecast(b(5:6), "uint16"));
            hdr.type = double(typecast(b(7:8), "uint16"));
            hdr.flags = double(typecast(b(9:10), "uint16"));
            hdr.header_len = double(typecast(b(11:12), "uint16"));
            hdr.session_id = double(typecast(b(13:16), "uint32"));
            hdr.seq = double(typecast(b(17:18), "uint16"));
            hdr.total_packets = double(typecast(b(19:20), "uint16"));
            hdr.byte_offset = double(typecast(b(21:24), "uint32"));
            hdr.payload_len = double(typecast(b(25:26), "uint16"));
            hdr.crc32 = double(typecast(b(29:32), "uint32"));
        end

        function crc = crc32(~, data)
            data = uint8(data(:));
            crcVal = uint32(hex2dec("FFFFFFFF"));
            poly = uint32(hex2dec("EDB88320"));
            for i = 1:numel(data)
                crcVal = bitxor(crcVal, uint32(data(i)));
                for j = 1:8
                    if bitand(crcVal, 1)
                        crcVal = bitxor(bitshift(crcVal, -1), poly);
                    else
                        crcVal = bitshift(crcVal, -1);
                    end
                end
            end
            crc = double(bitcmp(crcVal));
        end

        function ok = ensureSerial(app)
            ok = ~isempty(app.SerialObj) && isvalid(app.SerialObj);
            if ~ok
                app.StatusField.Value = "Connect serial first";
                app.appendLog("Serial not connected");
                app.flushLogView();
            end
        end

        function connectButtonPushed(app, ~)
            if isempty(app.SerialObj) || ~isvalid(app.SerialObj)
                port = string(app.PortDropDown.Value);
                if port == "NO_PORT"
                    app.StatusField.Value = "No available serial port";
                    return;
                end
                baud = str2double(app.BaudDropDown.Value);
                app.SerialObj = serialport(port, baud);
                configureTerminator(app.SerialObj, "LF");
                configureCallback(app.SerialObj, "terminator", @(src, evt)app.recvLine(src, evt));
                app.ConnectButton.Text = "Disconnect";
                app.StatusField.Value = "Connected: " + port;
                app.appendLog("Connected: " + port + " @ " + baud);
            else
                configureCallback(app.SerialObj, "off");
                delete(app.SerialObj);
                app.SerialObj = [];
                app.ConnectButton.Text = "Connect";
                app.StatusField.Value = "Disconnected";
                app.appendLog("Serial disconnected");
            end
        end

        function sendConfigButtonPushed(app, ~)
            if ~app.ensureSerial()
                return;
            end
            app.EthChannelReady = false;
            cmd = sprintf('%d %d %d %d %d %d %d %d %d', ...
                round(app.RpField.Value), round(app.LeField.Value), round(app.SrField.Value), ...
                round(app.RvField.Value), round(app.TvField.Value), round(app.TpField.Value), ...
                round(app.ColsField.Value), round(app.Nc0Field.Value), round(app.FcField.Value));
            writeline(app.SerialObj, cmd);
            app.StatusField.Value = "Config sent";
            if ~isempty(app.EthStatusField) && isvalid(app.EthStatusField)
                app.EthStatusField.Value = "Waiting channel data";
            end
            app.appendLog("TX CONFIG: " + string(cmd));
        end

        function receiveHdButtonPushed(app, ~)
            if ~app.ensureSerial()
                return;
            end
            app.resetHdBuffers();
            app.RxLog = strings(0, 1);
            app.PendingLogCount = 0;
            app.LogArea.Value = {'Receiving H/D data...'};
            drawnow limitrate;
            app.ParseStage = "hd_wait";
            app.HdRows = max(1, round(app.LeField.Value * app.SrField.Value));
            app.HdCols = max(1, round(app.ColsField.Value));
            app.HdTargetCount = app.HdRows * app.HdCols * 3;
            app.HReal = zeros(app.HdRows, app.HdCols);
            app.HImag = zeros(app.HdRows, app.HdCols);
            app.DMat = zeros(app.HdRows, app.HdCols);
            app.TabGroup.SelectedTab = app.TimeFreqTab;
            writeline(app.SerialObj, '1');
            app.StatusField.Value = "Waiting for H/D data";
            app.appendLog("TX CMD: 1");
        end

        function receiveTrackButtonPushed(app, ~)
            if ~app.ensureSerial()
                return;
            end
            app.resetTrackBuffers();
            app.RxLog = strings(0, 1);
            app.PendingLogCount = 0;
            app.LogArea.Value = {'Receiving Tx/Rx track...'};
            drawnow limitrate;
            app.ParseStage = "track_wait";
            app.TrackRows = max(1, ceil(app.LeField.Value * app.SrField.Value) + 1);
            app.TrackTargetCount = app.TrackRows * 2;
            app.RTrack = nan(app.TrackRows, 3);
            app.TTrack = nan(app.TrackRows, 3);
            app.TabGroup.SelectedTab = app.ChannelTab;
            writeline(app.SerialObj, '2');
            app.StatusField.Value = "Waiting for track data";
            app.appendLog("TX CMD: 2");
        end

        function runPsConvButtonPushed(app, ~)
            app.startConvReceive("PS", '3');
        end

        function runPlConvButtonPushed(app, ~)
            app.startConvReceive("PL", '4');
        end

        function plSelfTestButtonPushed(app, ~)
            if ~app.ensureSerial()
                return;
            end
            app.RxLog = strings(0, 1);
            app.PendingLogCount = 0;
            app.LogArea.Value = {'Running PL self test...'};
            drawnow limitrate;
            app.ParseStage = "selftest";
            app.TabGroup.SelectedTab = app.ConvTab;
            writeline(app.SerialObj, '5');
            app.StatusField.Value = "Waiting for PL self test output";
            app.appendLog("TX CMD: 5");
        end

        function runBenchmarkButtonPushed(app, ~)
            if ~app.ensureSerial()
                return;
            end
            app.BenchmarkData = struct();
            app.RxLog = strings(0, 1);
            app.PendingLogCount = 0;
            app.LogArea.Value = {'Running acceleration benchmark...'};
            drawnow limitrate;
            app.ParseStage = "benchmark_wait";
            if ~isempty(app.BenchmarkTab) && isvalid(app.BenchmarkTab)
                app.TabGroup.SelectedTab = app.BenchmarkTab;
            end
            writeline(app.SerialObj, '6');
            app.StatusField.Value = "Waiting for benchmark output";
            app.appendLog("TX CMD: 6");
            app.renderBenchmarkPage();
        end

        function startConvReceive(app, mode, cmd)
            if ~app.ensureSerial()
                return;
            end
            app.resetConvBuffers(mode);
            app.RxLog = strings(0, 1);
            app.PendingLogCount = 0;
            app.LogArea.Value = {char("Receiving " + mode + " convolution...")};
            drawnow limitrate;
            app.ParseStage = "conv_wait";
            app.TabGroup.SelectedTab = app.ConvTab;
            writeline(app.SerialObj, cmd);
            app.StatusField.Value = "Waiting for " + mode + " convolution output";
            app.appendLog("TX CMD: " + string(cmd));
        end

        function recvLine(app, src, ~)
            linesRead = 0;
            while src.NumBytesAvailable > 0
                try
                    line = strtrim(string(readline(src)));
                    if strlength(line) == 0
                        continue;
                    end
                    linesRead = linesRead + 1;
                    app.appendLog("RX: " + line);
                    app.parseSerialLine(line);
                    if mod(linesRead, app.LogFlushEvery) == 0
                        app.flushLogView();
                    end
                catch ME
                    app.appendLog("Serial read error: " + string(ME.message));
                    break;
                end
            end
            if linesRead > 0
                app.flushLogView();
            end
        end

        function parseSerialLine(app, line)
            if strcmpi(line, "MAIN_LOOP_READY") || startsWith(line, "ETH bulk channel data registered")
                app.EthChannelReady = true;
                if ~isempty(app.EthStatusField) && isvalid(app.EthStatusField)
                    app.EthStatusField.Value = "ETH channel ready";
                end
                return;
            end
            if strcmpi(line, "BENCH_START") || strcmpi(line, "BENCH_END") || ...
                    startsWith(line, "TRIG_BENCH") || startsWith(line, "TRIG_DETAIL") || ...
                    startsWith(line, "CONV_BENCH") || ...
                    startsWith(app.ParseStage, "benchmark")
                app.parseBenchmarkLine(line);
                return;
            end
            if strcmpi(line, "H_real") || strcmpi(line, "H_image") || strcmpi(line, "delay") || ...
                    startsWith(app.ParseStage, "hd_")
                app.parseHdLine(line);
                return;
            end
            if strcmpi(line, "R_TRACK_START") || strcmpi(line, "T_TRACK_START") || ...
                    startsWith(app.ParseStage, "track_")
                app.parseTrackLine(line);
                return;
            end
            app.parseConvolutionLine(line);
        end

        function resetHdBuffers(app)
            app.HReal = [];
            app.HImag = [];
            app.DMat = [];
            app.HMat = [];
            app.Hf = [];
            app.HfDb = [];
            app.FreqOffsetHz = [];
            app.FreqRfHz = [];
            app.AcfValues = [];
            app.AcfLagFrames = [];
            app.AcfMean = [];
            app.AcfLagSeconds = [];
            app.AcfTimeSeconds = [];
            app.HdRows = 0;
            app.HdCols = 0;
            app.HdDataCount = 0;
            app.HdTargetCount = 0;
            app.LastHdData = struct();
        end

        function resetTrackBuffers(app)
            app.RTrack = [];
            app.TTrack = [];
            app.TrackRows = 0;
            app.TrackDataCount = 0;
            app.TrackTargetCount = 0;
            app.LastTrackData = struct();
        end

        function parseHdLine(app, line)
            if strcmpi(line, "H_real")
                app.ParseStage = "hd_h_real";
                app.StatusField.Value = "Receiving H real";
                return;
            end
            if strcmpi(line, "H_image")
                app.ParseStage = "hd_h_imag";
                app.StatusField.Value = "Receiving H imag";
                return;
            end
            if strcmpi(line, "delay")
                app.ParseStage = "hd_delay";
                app.StatusField.Value = "Receiving delay";
                return;
            end
            if app.HdRows <= 0 || app.HdCols <= 0
                app.HdRows = max(1, round(app.LeField.Value * app.SrField.Value));
                app.HdCols = max(1, round(app.ColsField.Value));
                app.HdTargetCount = app.HdRows * app.HdCols * 3;
                app.HReal = zeros(app.HdRows, app.HdCols);
                app.HImag = zeros(app.HdRows, app.HdCols);
                app.DMat = zeros(app.HdRows, app.HdCols);
            end

            numPattern = '([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)';
            tok = regexp(line, ['\[(\d+)\]\[(\d+)\]=' numPattern], 'tokens');
            if isempty(tok)
                return;
            end
            r = str2double(tok{1}{1}) + 1;
            c = str2double(tok{1}{2}) + 1;
            val = str2double(tok{1}{3});
            if r < 1 || r > app.HdRows || c < 1 || c > app.HdCols
                return;
            end

            if app.ParseStage == "hd_h_real"
                app.HReal(r, c) = val;
            elseif app.ParseStage == "hd_h_imag"
                app.HImag(r, c) = val;
            elseif app.ParseStage == "hd_delay"
                app.DMat(r, c) = val;
            else
                return;
            end

            app.HdDataCount = app.HdDataCount + 1;
            if mod(app.HdDataCount, 250) == 0 || app.HdDataCount == app.HdTargetCount
                app.StatusField.Value = sprintf('Receiving H/D: %d/%d', app.HdDataCount, app.HdTargetCount);
            end
            if app.HdDataCount >= app.HdTargetCount
                app.finishHdReceive();
            end
        end

        function parseTrackLine(app, line)
            if strcmpi(line, "R_TRACK_START")
                if app.TrackRows <= 0
                    app.TrackRows = max(1, ceil(app.LeField.Value * app.SrField.Value) + 1);
                    app.TrackTargetCount = app.TrackRows * 2;
                    app.RTrack = nan(app.TrackRows, 3);
                    app.TTrack = nan(app.TrackRows, 3);
                end
                app.ParseStage = "track_r";
                app.StatusField.Value = "Receiving Rx track";
                return;
            end
            if strcmpi(line, "T_TRACK_START")
                if app.TrackRows <= 0
                    app.TrackRows = max(1, ceil(app.LeField.Value * app.SrField.Value) + 1);
                    app.TrackTargetCount = app.TrackRows * 2;
                    app.RTrack = nan(app.TrackRows, 3);
                    app.TTrack = nan(app.TrackRows, 3);
                end
                app.ParseStage = "track_t";
                app.StatusField.Value = "Receiving Tx track";
                return;
            end

            numPattern = '([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)';
            tok = regexp(line, ['^(\d+)\s+' numPattern '\s+' numPattern '\s+' numPattern '$'], 'tokens');
            if isempty(tok) || ~(app.ParseStage == "track_r" || app.ParseStage == "track_t")
                return;
            end

            idx = str2double(tok{1}{1}) + 1;
            if idx < 1 || idx > app.TrackRows
                return;
            end
            point = [str2double(tok{1}{2}), str2double(tok{1}{3}), str2double(tok{1}{4})];
            if app.ParseStage == "track_r"
                if any(isnan(app.RTrack(idx, :)))
                    app.TrackDataCount = app.TrackDataCount + 1;
                end
                app.RTrack(idx, :) = point;
            else
                if any(isnan(app.TTrack(idx, :)))
                    app.TrackDataCount = app.TrackDataCount + 1;
                end
                app.TTrack(idx, :) = point;
            end

            if mod(app.TrackDataCount, 20) == 0 || app.TrackDataCount >= app.TrackTargetCount
                app.StatusField.Value = sprintf('Receiving tracks: %d/%d', ...
                    min(app.TrackDataCount, app.TrackTargetCount), app.TrackTargetCount);
            end
            if app.TrackDataCount >= app.TrackTargetCount
                app.finishTrackReceive();
            end
        end

        function finishTrackReceive(app)
            app.ParseStage = "";
            app.RTrack = app.cleanTrackRows(app.RTrack);
            app.TTrack = app.cleanTrackRows(app.TTrack);
            RTrack = app.RTrack;
            TTrack = app.TTrack;
            save(app.outputFile('channel_track_last.mat'), 'RTrack', 'TTrack');
            app.LastTrackData = struct('RTrack', RTrack, 'TTrack', TTrack);
            app.renderChannelFeaturePage();
            app.TabGroup.SelectedTab = app.ChannelTab;
            app.saveRxLog(app.outputFile('channel_track_last_rx.txt'));
            app.flushLogView();
            app.StatusField.Value = sprintf('Track done: Rx %d pts, Tx %d pts', size(RTrack, 1), size(TTrack, 1));
            app.appendLog(app.StatusField.Value);
        end

        function track = cleanTrackRows(~, track)
            if isempty(track)
                return;
            end
            valid = all(isfinite(track), 2);
            track = track(valid, :);
        end

        function finishHdReceive(app)
            app.ParseStage = "";
            app.HMat = app.HReal + 1i * app.HImag;
            app.computeFrequencyResponse();
            app.computeAcfResponse();
            app.LastHdData = struct('HMat', app.HMat, 'DMat', app.DMat, ...
                'FreqRfHz', app.FreqRfHz, 'FreqOffsetHz', app.FreqOffsetHz, ...
                'Hf', app.Hf, 'HfDb', app.HfDb, ...
                'AcfValues', app.AcfValues, 'AcfLagFrames', app.AcfLagFrames, ...
                'AcfMean', app.AcfMean, 'AcfLagSeconds', app.AcfLagSeconds, ...
                'AcfTimeSeconds', app.AcfTimeSeconds);
            app.saveHdData();
            app.TotalPages = max(1, size(app.HMat, 1));
            app.CurrentPage = 1;
            app.updatePageField();
            app.renderAllPages();
            app.TabGroup.SelectedTab = app.TimeFreqTab;
            app.saveRxLog(app.outputFile('channel_hd_last_rx.txt'));
            app.flushLogView();
            app.StatusField.Value = sprintf('H/D done: %dx%d', size(app.HMat, 1), size(app.HMat, 2));
            app.appendLog(app.StatusField.Value);
        end

        function computeFrequencyResponse(app)
            if isempty(app.HMat) || isempty(app.DMat)
                return;
            end
            fc = app.FcField.Value;
            B = app.FreqSpanHz;
            app.FreqOffsetHz = linspace(-B / 2, B / 2, app.FreqPointCount);
            app.FreqRfHz = fc + app.FreqOffsetHz;
            rows = min(size(app.HMat, 1), size(app.DMat, 1));
            app.Hf = complex(zeros(rows, numel(app.FreqOffsetHz)));
            for t = 1:rows
                h = app.HMat(t, :);
                d = app.DMat(t, :);
                valid = isfinite(h) & isfinite(d) & abs(h) > 0 & d >= 0 & d < 1;
                if any(valid)
                    app.Hf(t, :) = h(valid) * exp(-1i * 2 * pi * (d(valid).') * app.FreqOffsetHz);
                end
            end
            app.HfDb = 20 * log10(abs(app.Hf) + eps);
        end

        function computeAcfResponse(app)
            app.AcfValues = [];
            app.AcfLagFrames = [];
            app.AcfMean = [];
            app.AcfLagSeconds = [];
            app.AcfTimeSeconds = [];
            if isempty(app.HMat)
                return;
            end

            cirGrid = app.buildInstantaneousCirGrid(app.HMat, app.DMat);
            rows = size(cirGrid, 1);
            if rows < 1
                return;
            end

            maxLag = rows - 1;
            acf = nan(rows, maxLag + 1);
            for t = 1:rows
                localStart = max(1, t - 3);
                localEnd = min(rows, t + 3);
                for lag = 0:maxLag
                    corrVals = nan(localEnd - localStart + 1, 1);
                    cIdx = 0;
                    for u = localStart:localEnd
                        if u + lag <= rows
                            v = u + lag;
                        elseif u - lag >= 1
                            v = u - lag;
                        else
                            continue;
                        end
                        h0 = cirGrid(u, :);
                        h1 = cirGrid(v, :);
                        valid = isfinite(real(h0)) & isfinite(imag(h0)) & ...
                            isfinite(real(h1)) & isfinite(imag(h1));
                        if any(valid)
                            p0 = sum(abs(h0(valid)).^2);
                            p1 = sum(abs(h1(valid)).^2);
                            denom = sqrt(p0 * p1);
                            if isfinite(denom) && denom > 0
                                cIdx = cIdx + 1;
                                corrVals(cIdx) = abs(sum(h0(valid) .* conj(h1(valid)))) / denom;
                            end
                        end
                    end
                    if cIdx > 0
                        acf(t, lag + 1) = mean(corrVals(1:cIdx), 'omitnan');
                    end
                end
                acf(t, 1) = 1;
            end
            acf = min(max(acf, 0), 1);

            app.AcfValues = acf;
            app.AcfLagFrames = 0:maxLag;
            app.AcfMean = mean(acf, 1, 'omitnan');
            app.AcfLagSeconds = linspace(0, 0.08, maxLag + 1);
            leSeconds = app.LeField.Value;
            if ~isfinite(leSeconds) || leSeconds <= 0
                leSeconds = max(rows - 1, 1);
            end
            app.AcfTimeSeconds = linspace(0, leSeconds, rows);
        end

        function saveHdData(app)
            H_mat = app.HMat;
            D_mat = app.DMat;
            HReal = app.HReal;
            HImag = app.HImag;
            HAbs = abs(H_mat);
            HPhase = angle(H_mat);
            [HClean, DClean, validCount] = app.cleanChannelDataForFeatures();
            FreqOffsetHz = app.FreqOffsetHz;
            FreqRfHz = app.FreqRfHz;
            Hf = app.Hf;
            HfDb = app.HfDb;
            AcfValues = app.AcfValues;
            AcfLagFrames = app.AcfLagFrames;
            AcfMean = app.AcfMean;
            AcfLagSeconds = app.AcfLagSeconds;
            AcfTimeSeconds = app.AcfTimeSeconds;
            params = struct( ...
                'rp', app.RpField.Value, ...
                'le', app.LeField.Value, ...
                'sr', app.SrField.Value, ...
                'rv', app.RvField.Value, ...
                'tv', app.TvField.Value, ...
                'tp', app.TpField.Value, ...
                'cols', app.ColsField.Value, ...
                'Nc0', app.Nc0Field.Value, ...
                'fc', app.FcField.Value, ...
                'hdRows', app.HdRows, ...
                'hdCols', app.HdCols, ...
                'hdDataCount', app.HdDataCount, ...
                'hdTargetCount', app.HdTargetCount);
            hdStats = struct( ...
                'rows', size(H_mat, 1), ...
                'cols', size(H_mat, 2), ...
                'nonzeroHCount', nnz(H_mat), ...
                'validDelayCount', nnz(isfinite(D_mat) & D_mat > 0 & D_mat < 1), ...
                'validCleanPathCount', sum(validCount), ...
                'validCleanPathPerSnapshot', validCount);
            save(app.outputFile('channel_hd_last.mat'), ...
                'H_mat', 'D_mat', 'HReal', 'HImag', 'HAbs', 'HPhase', ...
                'HClean', 'DClean', 'validCount', 'params', 'hdStats', ...
                'FreqOffsetHz', 'FreqRfHz', 'Hf', 'HfDb', ...
                'AcfValues', 'AcfLagFrames', 'AcfMean', ...
                'AcfLagSeconds', 'AcfTimeSeconds');

            timestamp = char(datetime('now', 'Format', 'yyyyMMdd_HHmmss'));
            snapshotFile = app.outputFile(['channel_hd_' timestamp '.mat']);
            save(snapshotFile, ...
                'H_mat', 'D_mat', 'HReal', 'HImag', 'HAbs', 'HPhase', ...
                'HClean', 'DClean', 'validCount', 'params', 'hdStats', ...
                'FreqOffsetHz', 'FreqRfHz', 'Hf', 'HfDb', ...
                'AcfValues', 'AcfLagFrames', 'AcfMean', ...
                'AcfLagSeconds', 'AcfTimeSeconds');

            writematrix(HReal, app.outputFile('channel_H_real_last.csv'));
            writematrix(HImag, app.outputFile('channel_H_imag_last.csv'));
            writematrix(HAbs, app.outputFile('channel_H_abs_last.csv'));
            writematrix(HPhase, app.outputFile('channel_H_phase_last.csv'));
            writematrix(D_mat, app.outputFile('channel_D_last.csv'));
            writematrix(real(HClean), app.outputFile('channel_H_clean_real_last.csv'));
            writematrix(imag(HClean), app.outputFile('channel_H_clean_imag_last.csv'));
            writematrix(DClean, app.outputFile('channel_D_clean_last.csv'));
            writematrix(validCount, app.outputFile('channel_valid_path_count_last.csv'));

            app.appendLog("Saved H/D: " + string(app.outputFile('channel_hd_last.mat')));
            app.appendLog("Saved H/D CSV: channel_H_real_last.csv, channel_H_imag_last.csv, channel_D_last.csv");
        end

        function resetConvBuffers(app, mode)
            if nargin < 2
                mode = "";
            end
            app.CurrentConvMode = string(mode);
            app.ConvX = [];
            app.ConvYReal = [];
            app.ConvYImag = [];
            app.ConvYIndex = [];
            app.ConvMeta = struct();
            app.PlStats = struct();
            app.TxLevel = [];
            app.RxNorm = [];
            app.TxBit = [];
            app.RxBit = [];
            app.SnapshotCount = 0;
            app.SamplesPerSnapshot = 0;
            app.SymbolsPerSnapshot = 0;
            app.CurrentPage = 1;
            app.TotalPages = 1;
            app.updatePageField();
            app.ModeField.Value = char(mode);
            app.BerField.Value = 'NaN';
            app.ErrorCountField.Value = 0;
            app.BitCountField.Value = 0;
            app.PlMetricArea.Value = {'No PL metrics yet'};
        end

        function parseConvolutionLine(app, line)
            if strcmpi(line, "PL_SELFTEST_START")
                app.ParseStage = "selftest";
                app.StatusField.Value = "Receiving PL self test";
                return;
            end
            if strcmpi(line, "PL_SELFTEST_END")
                app.ParseStage = "";
                app.StatusField.Value = "PL self test complete";
                app.saveRxLog(app.outputFile('channel_pl_selftest_last_rx.txt'));
                app.flushLogView();
                return;
            end
            if startsWith(line, "PL_SELFTEST_ERROR")
                app.ParseStage = "";
                app.StatusField.Value = line;
                app.appendLog("ERROR detail: " + line);
                return;
            end
            if strcmpi(line, "CONV_DEMO_START")
                app.resetConvBuffers("PS");
                app.ParseStage = "conv_meta";
                app.StatusField.Value = "Receiving PS convolution";
                return;
            end
            if strcmpi(line, "PL_CONV_DEMO_START")
                app.resetConvBuffers("PL");
                app.ParseStage = "conv_meta";
                app.StatusField.Value = "Receiving PL convolution";
                return;
            end
            if startsWith(line, "CONV_DEMO_ERROR") || startsWith(line, "PL_CONV_DEMO_ERROR")
                app.ParseStage = "";
                app.StatusField.Value = line;
                app.appendLog("ERROR detail: " + line);
                return;
            end
            if startsWith(line, "snapshots=")
                app.parseMetaLine(line);
                return;
            end
            if startsWith(line, "q15_scale=")
                app.parseKeyValueLine(line, "pl");
                app.renderPlMetrics();
                return;
            end
            if startsWith(line, "max_abs_err=")
                app.parseKeyValueLine(line, "pl");
                app.renderPlMetrics();
                return;
            end
            if strcmpi(line, "X_FIRST")
                app.ParseStage = "conv_x";
                return;
            end
            if strcmpi(line, "Y_FIRST")
                app.ParseStage = "conv_y";
                return;
            end
            if strcmpi(line, "CONV_DEMO_END") || strcmpi(line, "PL_CONV_DEMO_END")
                app.ParseStage = "";
                app.finishConvolutionReceive();
                return;
            end

            numPattern = '([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)';
            if app.ParseStage == "conv_x"
                tok = regexp(line, ['^x\[(\d+)\]=' numPattern '$'], 'tokens');
                if ~isempty(tok)
                    idx = str2double(tok{1}{1}) + 1;
                    app.ConvX(idx, 1) = str2double(tok{1}{2});
                end
            elseif app.ParseStage == "conv_y"
                tok = regexp(line, ['^y\[(\d+)\]=' numPattern '\s+' numPattern '$'], 'tokens');
                if ~isempty(tok)
                    app.ConvYIndex(end + 1, 1) = str2double(tok{1}{1});
                    app.ConvYReal(end + 1, 1) = str2double(tok{1}{2});
                    app.ConvYImag(end + 1, 1) = str2double(tok{1}{3});
                end
            end
        end

        function parseMetaLine(app, line)
            app.ConvMeta.raw = char(line);
            app.parseKeyValueLine(line, "meta");
            if isfield(app.ConvMeta, 'snapshots')
                app.SnapshotCount = app.ConvMeta.snapshots;
            end
            if isfield(app.ConvMeta, 'x_len') && app.SnapshotCount > 0
                app.SamplesPerSnapshot = round(app.ConvMeta.x_len / app.SnapshotCount);
            end
            if app.SnapshotCount > 0
                app.TotalPages = app.SnapshotCount;
                app.CurrentPage = 1;
                app.updatePageField();
            end
        end

        function parseKeyValueLine(app, line, target)
            pairs = regexp(line, '([A-Za-z_]\w*)=([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)', 'tokens');
            for k = 1:numel(pairs)
                key = pairs{k}{1};
                val = str2double(pairs{k}{2});
                if target == "pl"
                    app.PlStats.(key) = val;
                else
                    app.ConvMeta.(key) = val;
                end
            end
        end

        function data = parseKeyValueStruct(~, line)
            data = struct();
            pairs = regexp(line, '([A-Za-z_]\w*)=([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)', 'tokens');
            for k = 1:numel(pairs)
                key = matlab.lang.makeValidName(pairs{k}{1});
                data.(key) = str2double(pairs{k}{2});
            end
        end

        function parseBenchmarkLine(app, line)
            if strcmpi(line, "BENCH_START")
                app.BenchmarkData = struct();
                app.ParseStage = "benchmark";
                app.StatusField.Value = "Receiving benchmark";
                if ~isempty(app.BenchmarkTab) && isvalid(app.BenchmarkTab)
                    app.TabGroup.SelectedTab = app.BenchmarkTab;
                end
                app.renderBenchmarkPage();
                return;
            end
            if startsWith(line, "TRIG_BENCH")
                app.BenchmarkData.trig = app.parseKeyValueStruct(line);
                app.renderBenchmarkPage();
                return;
            end
            if startsWith(line, "TRIG_DETAIL")
                app.BenchmarkData.trig_detail = app.parseKeyValueStruct(line);
                app.renderBenchmarkPage();
                return;
            end
            if startsWith(line, "CONV_BENCH_ERROR")
                app.BenchmarkData.conv_error = char(line);
                app.StatusField.Value = line;
                app.renderBenchmarkPage();
                return;
            end
            if startsWith(line, "CONV_BENCH")
                app.BenchmarkData.conv = app.parseKeyValueStruct(line);
                app.renderBenchmarkPage();
                return;
            end
            if strcmpi(line, "BENCH_END")
                app.ParseStage = "";
                app.saveBenchmarkData();
                app.saveRxLog(app.outputFile('channel_benchmark_last_rx.txt'));
                app.renderBenchmarkPage();
                app.flushLogView();
                app.StatusField.Value = "Benchmark complete";
                app.appendLog(app.StatusField.Value);
                return;
            end
        end

        function saveBenchmarkData(app)
            if isempty(fieldnames(app.BenchmarkData))
                return;
            end
            BenchmarkData = app.BenchmarkData;
            save(app.outputFile('channel_benchmark_last.mat'), 'BenchmarkData');
        end

        function v = getStructValue(~, s, name, defaultValue)
            if nargin < 4
                defaultValue = NaN;
            end
            if isstruct(s) && isfield(s, name)
                v = s.(name);
            else
                v = defaultValue;
            end
        end

        function text = formatBenchmarkValue(~, value)
            if isstring(value) || ischar(value)
                text = char(value);
                return;
            end
            if isempty(value) || ~isnumeric(value) || ~isscalar(value) || ~isfinite(value)
                text = 'NaN';
                return;
            end
            if abs(value - round(value)) < 1e-9 && abs(value) < 1e12
                text = sprintf('%.0f', value);
            elseif abs(value) >= 1e5 || (abs(value) > 0 && abs(value) < 1e-3)
                text = sprintf('%.6e', value);
            else
                text = sprintf('%.6g', value);
            end
        end

        function text = formatCycleValue(app, value)
            if isempty(value) || ~isnumeric(value) || ~isscalar(value) || ~isfinite(value)
                text = 'NaN cycles';
                return;
            end
            text = [app.formatBenchmarkValue(value), ' cycles'];
        end

        function text = cycleRatioText(~, baselineCycles, accelCycles, accelName)
            if nargin < 4
                accelName = 'Hardware';
            end
            if ~isfinite(baselineCycles) || ~isfinite(accelCycles) || baselineCycles <= 0 || accelCycles <= 0
                text = [accelName, ' ratio unavailable'];
                return;
            end
            speedup = baselineCycles / accelCycles;
            if speedup >= 1.0
                text = sprintf('%s faster by %.2fx', accelName, speedup);
            else
                text = sprintf('%s slower by %.2fx', accelName, 1.0 / speedup);
            end
        end

        function drawCycleBars(app, ax, values, labels, colors)
            values = values(:);
            cla(ax);
            b = barh(ax, values, 0.52);
            if isprop(b, 'FaceColor')
                b.FaceColor = 'flat';
                b.CData = colors;
            end
            ax.YTick = 1:numel(labels);
            ax.YTickLabel = labels;
            xlabel(ax, 'Cycles for the same batch');
            grid(ax, 'on');
            app.styleFeatureAxes(ax);
            finiteVals = values(isfinite(values));
            if ~isempty(finiteVals)
                xmax = max(finiteVals);
                if xmax <= 0
                    xmax = 1;
                end
                xlim(ax, [0, xmax * 1.28]);
                for k = 1:numel(values)
                    if isfinite(values(k))
                        text(ax, values(k) + xmax * 0.025, k, app.formatCycleValue(values(k)), ...
                            'FontName', 'Consolas', 'FontSize', 10, ...
                            'VerticalAlignment', 'middle', 'Color', [0.090 0.120 0.160]);
                    end
                end
            end
        end

        function drawSpeedupBars(app, ax, values, labels, colors)
            values = values(:);
            cla(ax);
            b = bar(ax, values, 0.48);
            if isprop(b, 'FaceColor')
                b.FaceColor = 'flat';
                b.CData = colors;
            end
            ax.XTick = 1:numel(labels);
            ax.XTickLabel = labels;
            ax.XTickLabelRotation = 0;
            ylabel(ax, 'Speedup (x)');
            grid(ax, 'on');
            app.styleFeatureAxes(ax);
            finiteVals = values(isfinite(values) & values > 0);
            if ~isempty(finiteVals)
                ymax = max(finiteVals);
                ylim(ax, [0, max(1.2, ymax * 1.24)]);
                for k = 1:numel(values)
                    if isfinite(values(k)) && values(k) > 0
                        text(ax, k, values(k) + ymax * 0.035, sprintf('%.2fx', values(k)), ...
                            'HorizontalAlignment', 'center', 'FontName', 'Consolas', ...
                            'FontSize', 11, 'FontWeight', 'bold', 'Color', [0.090 0.120 0.160]);
                    end
                end
            end
        end

        function drawErrorBars(app, ax, values, labels, colors)
            values = values(:);
            cla(ax);
            plotValues = values;
            plotValues(~isfinite(plotValues) | plotValues <= 0) = NaN;
            b = bar(ax, plotValues, 0.48);
            if isprop(b, 'FaceColor')
                b.FaceColor = 'flat';
                b.CData = colors;
            end
            ax.XTick = 1:numel(labels);
            ax.XTickLabel = labels;
            ax.XTickLabelRotation = 0;
            ylabel(ax, 'Error (log scale)');
            set(ax, 'YScale', 'log');
            grid(ax, 'on');
            app.styleFeatureAxes(ax);
            finiteVals = plotValues(isfinite(plotValues));
            if ~isempty(finiteVals)
                ymin = min(finiteVals);
                ymax = max(finiteVals);
                if ymin == ymax
                    ymin = ymin / 10;
                    ymax = ymax * 10;
                end
                ylim(ax, [max(ymin / 3, realmin), ymax * 3]);
                for k = 1:numel(plotValues)
                    if isfinite(plotValues(k))
                        text(ax, k, plotValues(k) * 1.28, app.formatBenchmarkValue(values(k)), ...
                            'HorizontalAlignment', 'center', 'FontName', 'Consolas', ...
                            'FontSize', 10, 'FontWeight', 'bold', 'Color', [0.090 0.120 0.160]);
                    end
                end
            end
        end

        function finishConvolutionReceive(app)
            app.saveRxLog(app.outputFile("channel_convolution_" + lower(app.CurrentConvMode) + "_last_rx.txt"));
            metrics = app.demodulateCurrentResult();
            result = struct('mode', app.CurrentConvMode, 'x', app.ConvX, ...
                'y', complex(app.ConvYReal, app.ConvYImag), 'yIndex', app.ConvYIndex, ...
                'meta', app.ConvMeta, 'plStats', app.PlStats, ...
                'txLevel', app.TxLevel, 'rxNorm', app.RxNorm, ...
                'txBit', app.TxBit, 'rxBit', app.RxBit, 'metrics', metrics);
            if app.CurrentConvMode == "PL"
                app.LastPlConv = result;
            else
                app.LastPsConv = result;
            end
            app.compareLastPsPl();
            app.flushLogView();
            app.TabGroup.SelectedTab = app.ConvTab;
        end

        function metrics = demodulateCurrentResult(app)
            metrics = struct('ber', NaN, 'errCount', 0, 'bitCount', 0);
            if isempty(app.ConvX) || isempty(app.ConvYReal)
                app.StatusField.Value = "Convolution output is empty";
                return;
            end
            sps = max(1, round(app.SpsField.Value));
            x = app.ConvX(:);
            y = complex(app.ConvYReal(:), app.ConvYImag(:));
            numSymbols = floor(numel(x) / sps);
            if numSymbols < 1
                app.StatusField.Value = "x is shorter than one symbol";
                return;
            end

            app.TxLevel = zeros(numSymbols, 1);
            for k = 1:numSymbols
                idx = (k - 1) * sps + (1:sps);
                app.TxLevel(k) = mean(x(idx));
            end
            app.TxBit = app.TxLevel > 0.5;
            if app.SnapshotCount <= 0
                app.SnapshotCount = max(1, round(numel(x) / max(sps, 1)));
            end
            if app.SamplesPerSnapshot <= 0
                app.SamplesPerSnapshot = max(1, floor(numel(x) / app.SnapshotCount));
            end
            app.SymbolsPerSnapshot = max(1, floor(numSymbols / app.SnapshotCount));

            samplePhase = round(sps / 2) - 1;
            rxSample = nan(numSymbols, 1) + 1i * nan(numSymbols, 1);
            for k = 1:numSymbols
                targetIndex0 = (k - 1) * sps + samplePhase;
                rxSample(k) = app.sampleYAtIndex(y, targetIndex0);
            end

            app.RxNorm = nan(numSymbols, 1);
            for snap = 1:app.SnapshotCount
                symStart = (snap - 1) * app.SymbolsPerSnapshot + 1;
                symEnd = min(snap * app.SymbolsPerSnapshot, numSymbols);
                if symStart > numSymbols
                    continue;
                end
                idx = symStart:symEnd;
                oneMask = app.TxBit(idx) & isfinite(real(rxSample(idx))) & isfinite(imag(rxSample(idx)));
                if any(oneMask)
                    gain = mean(rxSample(idx(oneMask)));
                    if isfinite(real(gain)) && isfinite(imag(gain)) && abs(gain) > eps
                        rxEq = rxSample(idx) ./ gain;
                        app.RxNorm(idx) = real(rxEq);
                    end
                end
            end

            validMask = isfinite(app.RxNorm);
            app.RxBit = app.RxNorm >= 0.5;
            errCount = sum(app.RxBit(validMask) ~= app.TxBit(validMask));
            bitCount = sum(validMask);
            if bitCount > 0
                ber = errCount / bitCount;
            else
                ber = NaN;
            end
            metrics.ber = ber;
            metrics.errCount = errCount;
            metrics.bitCount = bitCount;

            app.TotalPages = max(1, app.SnapshotCount);
            app.CurrentPage = min(max(1, app.CurrentPage), app.TotalPages);
            app.updatePageField();
            app.renderConvolutionPage();
            app.renderPlMetrics();
            app.BerField.Value = sprintf('%.6g', ber);
            app.ErrorCountField.Value = errCount;
            app.BitCountField.Value = bitCount;
            app.ModeField.Value = char(app.CurrentConvMode);
            app.StatusField.Value = sprintf('%s done: x=%d y=%d BER=%.4g errors=%d/%d', ...
                app.CurrentConvMode, numel(x), numel(y), ber, errCount, bitCount);
            app.appendLog(app.StatusField.Value);
        end

        function sample = sampleYAtIndex(app, y, targetIndex0)
            sample = complex(NaN, NaN);
            if isempty(y)
                return;
            end
            if numel(app.ConvYIndex) == numel(y)
                pos = find(app.ConvYIndex == targetIndex0, 1);
                if ~isempty(pos)
                    sample = y(pos);
                end
            else
                pos = targetIndex0 + 1;
                if pos >= 1 && pos <= numel(y)
                    sample = y(pos);
                end
            end
        end

        function compareLastPsPl(app)
            if isempty(fieldnames(app.LastPsConv)) || isempty(fieldnames(app.LastPlConv))
                return;
            end
            ps = app.LastPsConv;
            pl = app.LastPlConv;
            [psY, plY] = app.alignConvResults(ps.y, ps.yIndex, pl.y, pl.yIndex);
            if isempty(psY)
                return;
            end
            err = plY - psY;
            maxAbs = max(abs(err));
            rmse = sqrt(mean(abs(err).^2));
            refPow = mean(abs(psY).^2);
            nmseDb = 10 * log10(mean(abs(err).^2) / max(refPow, eps));
            app.PlStats.matlab_max_abs_diff = maxAbs;
            app.PlStats.matlab_rmse = rmse;
            app.PlStats.matlab_nmse_db = nmseDb;
            app.renderPlMetrics();
        end

        function [aOut, bOut] = alignConvResults(~, a, aIdx, b, bIdx)
            aOut = [];
            bOut = [];
            if isempty(a) || isempty(b)
                return;
            end
            if numel(aIdx) == numel(a) && numel(bIdx) == numel(b)
                [commonIdx, ia, ib] = intersect(aIdx(:), bIdx(:));
                if isempty(commonIdx)
                    return;
                end
                aOut = a(ia);
                bOut = b(ib);
            else
                n = min(numel(a), numel(b));
                aOut = a(1:n);
                bOut = b(1:n);
            end
        end

        function renderPlMetrics(app)
            lines = strings(0, 1);
            if app.CurrentConvMode == "PL" || ~isempty(fieldnames(app.PlStats))
                lines(end + 1) = "PL / verification metrics";
                names = {'q15_scale', 'max_abs_err', 'rmse', 'nmse_db', ...
                    'invalid_paths', 'clipped_delay_paths', 'used_paths', ...
                    'ref_used_paths', 'max_delay', 'ref_max_delay', ...
                    'matlab_max_abs_diff', 'matlab_rmse', 'matlab_nmse_db'};
                for k = 1:numel(names)
                    name = names{k};
                    if isfield(app.PlStats, name)
                        lines(end + 1) = sprintf('%s = %.9g', name, app.PlStats.(name));
                    end
                end
            end
            if isempty(lines)
                lines = "No PL metrics yet";
            end
            app.PlMetricArea.Value = cellstr(lines);
        end

        function prevPageButtonPushed(app, ~)
            app.TotalPages = app.pageCountForSelectedTab();
            app.CurrentPage = max(1, app.CurrentPage - 1);
            app.renderAllPages();
        end

        function nextPageButtonPushed(app, ~)
            app.TotalPages = app.pageCountForSelectedTab();
            app.CurrentPage = min(app.TotalPages, app.CurrentPage + 1);
            app.renderAllPages();
        end

        function tabSelectionChanged(app)
            app.TotalPages = app.pageCountForSelectedTab();
            app.CurrentPage = min(max(1, app.CurrentPage), app.TotalPages);
            app.renderAllPages();
        end

        function updatePageField(app)
            app.PageField.Value = sprintf('%d/%d', app.CurrentPage, max(1, app.TotalPages));
        end

        function renderAllPages(app)
            app.TotalPages = app.pageCountForSelectedTab();
            app.CurrentPage = min(max(1, app.CurrentPage), app.TotalPages);
            app.updatePageField();
            app.renderTimeFrequencyPage();
            app.renderChannelFeaturePage();
            app.renderClusterEvolutionPage();
            app.renderAcfPage();
            app.renderConvolutionPage();
        end

        function pages = pageCountForSelectedTab(app)
            pages = 1;
            if ~isempty(app.TabGroup) && isvalid(app.TabGroup)
                selected = app.TabGroup.SelectedTab;
                if ~isempty(app.ClusterTab) && isvalid(app.ClusterTab) && selected == app.ClusterTab
                    pages = max(1, app.ClusterSnapshotCount);
                    return;
                end
                if ~isempty(app.ConvTab) && isvalid(app.ConvTab) && selected == app.ConvTab
                    pages = max(1, app.SnapshotCount);
                    return;
                end
                if ~isempty(app.AcfTab) && isvalid(app.AcfTab) && selected == app.AcfTab
                    if ~isempty(app.AcfValues)
                        pages = max(1, min(40, size(app.AcfValues, 1)));
                    elseif ~isempty(app.HMat)
                        pages = max(1, min(40, size(app.HMat, 1)));
                    else
                        pages = 1;
                    end
                    return;
                end
            end
            if ~isempty(app.HMat)
                pages = max(1, size(app.HMat, 1));
            end
        end

        function renderTimeFrequencyPage(app)
            cla(app.CirAxes, 'reset');
            cla(app.FreqCurveAxes);
            app.styleBlueWhiteAxes(app.FreqCurveAxes);
            if isempty(app.HMat) || isempty(app.DMat)
                title(app.CirAxes, 'Receive H/D first');
                title(app.FreqCurveAxes, 'Receive H/D first');
                return;
            end
            rows = size(app.HMat, 1);
            snap = min(max(1, app.CurrentPage), rows);
            h = app.HMat(snap, :);
            d = app.DMat(snap, :);
            valid = isfinite(h) & isfinite(d) & abs(h) > 0 & d >= 0 & d < 1;
            if any(valid)
                [dSorted, ord] = sort(d(valid));
                hSorted = h(valid);
                hSorted = hSorted(ord);
                stem(app.CirAxes, dSorted * 1e9, 20 * log10(abs(hSorted) + eps), ...
                    'filled', 'LineWidth', 1.1, 'MarkerSize', 4);
                grid(app.CirAxes, 'on');
                xlabel(app.CirAxes, 'Delay (ns)');
                ylabel(app.CirAxes, '|H_l| (dB)');
                title(app.CirAxes, sprintf('Snapshot %d CIR taps, paths=%d', snap, nnz(valid)));
            else
                text(app.CirAxes, 0.5, 0.5, 'No valid CIR paths', 'Units', 'normalized', ...
                    'HorizontalAlignment', 'center');
                title(app.CirAxes, sprintf('Snapshot %d CIR taps', snap));
            end

            if ~isempty(app.HfDb) && ~isempty(app.FreqRfHz)
                freqMHz = app.FreqRfHz / 1e6;
                curveDb = app.HfDb(snap, :);
                plot(app.FreqCurveAxes, freqMHz, curveDb, 'LineWidth', 1.4, ...
                    'Color', [0.02 0.25 0.62]);
                grid(app.FreqCurveAxes, 'on');
                xlim(app.FreqCurveAxes, [min(freqMHz), max(freqMHz)]);
                finiteCurve = curveDb(isfinite(curveDb));
                if ~isempty(finiteCurve)
                    ymax = max(finiteCurve);
                    ymin = min(finiteCurve);
                    if ymax - ymin < 2
                        mid = (ymax + ymin) / 2;
                        ylim(app.FreqCurveAxes, [mid - 1.5, mid + 1.5]);
                    else
                        ylim(app.FreqCurveAxes, [max(ymax - 60, ymin - 3), ymax + 3]);
                    end
                end
                xlabel(app.FreqCurveAxes, 'RF Frequency (MHz)');
                ylabel(app.FreqCurveAxes, '|H(f)| (dB)');
                title(app.FreqCurveAxes, sprintf('Snapshot %d H(f), fc=%.3f MHz, BW=%.1f MHz', ...
                    snap, app.FcField.Value / 1e6, app.FreqSpanHz / 1e6));
            end
        end

        function renderChannelFeaturePage(app)
            cla(app.PdpAxes, 'reset');
            cla(app.MetricAxes, 'reset');
            if ~isempty(app.SiAxes) && isvalid(app.SiAxes)
                cla(app.SiAxes, 'reset');
            end
            delete(findobj(app.ChannelTab, 'Type', 'ColorBar'));
            if isempty(app.HMat) || isempty(app.DMat)
                title(app.PdpAxes, 'Receive H/D first');
                title(app.MetricAxes, 'Receive H/D first');
                if ~isempty(app.SiAxes) && isvalid(app.SiAxes)
                    title(app.SiAxes, 'Receive H/D first');
                end
                return;
            end
            [HClean, DClean, validCount] = app.cleanChannelDataForFeatures();
            rows = size(HClean, 1);

            fmax = 0.05e9;
            f_s = -fmax:0.1e6:fmax;
            pdp = nan(rows, numel(f_s));
            for t = 1:rows
                valid = HClean(t, :) ~= 0 & DClean(t, :) > 0 & DClean(t, :) < 1;
                if any(valid)
                    delayRow = DClean(t, valid).';
                    hRow = HClean(t, valid).';
                    phaseMat = 2 * pi * delayRow * f_s;
                    sfdRow = sum(hRow .* exp(-1i * phaseMat), 1);
                    pdp(t, :) = 20 * log10(abs(ifft(sfdRow)) + eps);
                end
            end

            if rows > 1
                rDistance = app.RvField.Value * app.LeField.Value;
                yVec = (0:rows - 1) / (rows - 1) * rDistance;
            else
                yVec = 0;
            end
            xVec = (0:numel(f_s) - 1) ./ (2 * fmax) * 1e6;
            [X, Y] = meshgrid(xVec, yVec);

            pcolor(app.PdpAxes, X, Y, pdp);
            shading(app.PdpAxes, 'interp');
            colormap(app.PdpAxes, jet(256));
            axis(app.PdpAxes, 'tight');
            view(app.PdpAxes, 2);
            xlim(app.PdpAxes, [0 2]);
            if rows > 1
                ylim(app.PdpAxes, [0 max(yVec)]);
            end
            finitePdp = pdp(isfinite(pdp));
            if isempty(finitePdp)
                clim(app.PdpAxes, [-120 0]);
            else
                pMax = max(finitePdp);
                clim(app.PdpAxes, [pMax - 60, pMax]);
            end
            cb = colorbar(app.PdpAxes, 'Location', 'eastoutside');
            cb.Label.String = 'Power (dB)';
            xlabel(app.PdpAxes, 'Delay, \tau (\mus)', 'FontName', 'TimesNewRoman');
            ylabel(app.PdpAxes, 'Distance of Rx movement, d (m)', 'FontName', 'TimesNewRoman');
            title(app.PdpAxes, 'Time-Variant PDP', 'FontWeight', 'bold');

            rmsDelayUs = app.computeRmsDelaySpreadUs(HClean, DClean);
            rmsDelayS = sort(rmsDelayUs(isfinite(rmsDelayUs)) * 1e-6);
            if isempty(rmsDelayS)
                title(app.MetricAxes, 'RMS Delay Spread CDF - no valid paths');
            else
                app.plotPaperCdf(app.MetricAxes, rmsDelayS, [0.00 0.52 0.00], 'o', ...
                    'Simulation RMS DS');
                xlim(app.MetricAxes, app.paperCdfRange(rmsDelayS, 4e-7));
                title(app.MetricAxes, sprintf('RMS DS CDF | valid paths %.1f avg', mean(validCount)));
            end
            app.styleFeatureAxes(app.MetricAxes);
            xlabel(app.MetricAxes, 'RMS delay spread, \sigma_\tau (s)');
            ylabel(app.MetricAxes, 'CDF P(\sigma_\tau \leq abscissa)');

            siSeconds = app.computeStationarityIntervalSeconds(HClean, DClean, f_s);
            siSeconds = sort(siSeconds(isfinite(siSeconds) & siSeconds >= 0));
            if isempty(siSeconds)
                title(app.SiAxes, 'Stationarity Interval CDF - no valid data');
            else
                app.plotPaperCdf(app.SiAxes, siSeconds, [0.00 0.18 0.90], 'o', ...
                    'Simulation SI');
                xlim(app.SiAxes, app.paperCdfRange(siSeconds, 0.2));
                title(app.SiAxes, 'Stationary Interval CDF');
            end
            app.styleFeatureAxes(app.SiAxes);
            xlabel(app.SiAxes, 'Stationary interval, T_s (s)');
            ylabel(app.SiAxes, 'CDF P(T_s \leq abscissa)');
        end

        function renderAcfPage(app)
            if isempty(app.AcfAxes) || ~isvalid(app.AcfAxes)
                return;
            end
            cla(app.AcfAxes, 'reset');
            app.styleFeatureAxes(app.AcfAxes);
            if isempty(app.AcfValues) || isempty(app.AcfLagSeconds)
                title(app.AcfAxes, '请先接收 H/D 数据');
                xlabel(app.AcfAxes, 'Time difference, \Delta t (s)');
                ylabel(app.AcfAxes, 'Absolute value of local temporal ACF');
                return;
            end

            x = app.AcfLagSeconds;
            pageRows = min(40, size(app.AcfValues, 1));
            snap = min(max(1, app.CurrentPage), pageRows);
            y = app.AcfValues(snap, :);
            valid = isfinite(x) & isfinite(y);
            if ~any(valid)
                title(app.AcfAxes, sprintf('第 %d 帧 ACF 无有效数据', snap));
                return;
            end

            hold(app.AcfAxes, 'on');
            xv = x(valid);
            yv = y(valid);
            if numel(xv) >= 3
                xFine = linspace(min(xv), max(xv), 240);
                yFine = interp1(xv, yv, xFine, 'pchip');
                yFine = min(max(yFine, 0), 1);
            else
                xFine = xv;
                yFine = yv;
            end

            plot(app.AcfAxes, xFine, yFine, '-', ...
                'LineWidth', 2.0, 'Color', [0.02 0.12 0.84], ...
                'DisplayName', sprintf('t=%.2gs', app.AcfTimeSeconds(snap)));
            plot(app.AcfAxes, xv, yv, 'o', ...
                'LineStyle', 'none', 'MarkerSize', 5, ...
                'MarkerFaceColor', [1 1 1], ...
                'MarkerEdgeColor', [0.02 0.12 0.84], ...
                'LineWidth', 1.1, 'DisplayName', 'Simulation');

            scatter(app.AcfAxes, xv(1), yv(1), 48, [0.02 0.12 0.84], 'filled', ...
                'MarkerEdgeColor', [1 1 1], ...
                'DisplayName', 'Zero lag');
            hold(app.AcfAxes, 'off');

            if numel(xv) > 1 && max(xv) > min(xv)
                xlim(app.AcfAxes, [min(xv), max(xv)]);
            else
                xlim(app.AcfAxes, [xv(1) - 0.5, xv(1) + 0.5]);
            end
            ylim(app.AcfAxes, [0 1.02]);
            xlabel(app.AcfAxes, 'Time difference, \Delta t (s)');
            ylabel(app.AcfAxes, 'Absolute value of local temporal ACF');
            title(app.AcfAxes, sprintf('2D temporal ACF, frame %d/%d', snap, pageRows), ...
                'FontWeight', 'bold');
            legend(app.AcfAxes, 'Location', 'northeast');
        end

        function renderClusterEvolutionPage(app)
            if isempty(app.ClusterAxes) || ~isvalid(app.ClusterAxes)
                return;
            end
            cla(app.ClusterAxes, 'reset');
            if ~isempty(app.ClusterStatsTable) && isvalid(app.ClusterStatsTable)
                app.ClusterStatsTable.ColumnName = {'状态', '说明'};
                app.ClusterStatsTable.Data = {'状态', '请先通过以太网接收簇场景数据'};
            end
            if isempty(fieldnames(app.ClusterScene)) || ...
                    ~isfield(app.ClusterScene, 'Snapshots') || isempty(app.ClusterScene.Snapshots)
                title(app.ClusterAxes, '请先通过以太网接收簇场景数据');
                xlabel(app.ClusterAxes, 'X 坐标 (m)');
                ylabel(app.ClusterAxes, 'Y 坐标 (m)');
                zlabel(app.ClusterAxes, '高度 Z (m)');
                grid(app.ClusterAxes, 'on');
                view(app.ClusterAxes, 3);
                return;
            end

            snapshots = app.ClusterScene.Snapshots;
            clusters = app.ClusterScene.Clusters;
            snapIdx = min(max(1, app.CurrentPage), height(snapshots));
            snap = snapshots(snapIdx, :);
            snapNumber = snap.Snapshot;
            frameClusters = clusters(clusters.Snapshot == snapNumber, :);

            allX = [snapshots.TxX; snapshots.RxX; frameClusters.X];
            allY = [snapshots.TxY; snapshots.RxY; frameClusters.Y];
            allZ = [snapshots.TxZ; snapshots.RxZ; frameClusters.Z; snap.SeaHeight];
            allX = allX(isfinite(allX));
            allY = allY(isfinite(allY));
            allZ = allZ(isfinite(allZ));
            if isempty(allX), allX = [0; 1]; end
            if isempty(allY), allY = [0; 1]; end
            if isempty(allZ), allZ = [0; 1]; end
            xPad = max(12, 0.12 * max(range(allX), 1));
            yPad = max(12, 0.12 * max(range(allY), 1));
            zPad = max(6, 0.18 * max(range(allZ), 1));
            xLim = [min(allX) - xPad, max(allX) + xPad];
            yLim = [min(allY) - yPad, max(allY) + yPad];
            zLim = [min([allZ; snap.SeaHeight]) - zPad, max(allZ) + zPad];

            hold(app.ClusterAxes, 'on');
            app.ClusterAxes.Color = [0.965 0.975 0.985];
            [seaX, seaY] = meshgrid(linspace(xLim(1), xLim(2), 28), linspace(yLim(1), yLim(2), 22));
            seaZ = snap.SeaHeight + 0.22 * sin(0.055 * seaX + 0.35 * snapIdx) + ...
                0.16 * cos(0.075 * seaY - 0.20 * snapIdx);
            surf(app.ClusterAxes, seaX, seaY, seaZ, ...
                'FaceColor', [0.32 0.62 0.78], 'FaceAlpha', 0.30, ...
                'EdgeColor', [0.65 0.82 0.90], 'EdgeAlpha', 0.18, ...
                'DisplayName', '海面');

            plot3(app.ClusterAxes, snapshots.TxX, snapshots.TxY, snapshots.TxZ, ...
                '-', 'LineWidth', 1.4, 'Color', [0.12 0.34 0.70], ...
                'DisplayName', '无人机轨迹');
            plot3(app.ClusterAxes, snapshots.RxX, snapshots.RxY, snapshots.RxZ, ...
                '-', 'LineWidth', 1.4, 'Color', [0.72 0.20 0.14], ...
                'DisplayName', '接收端轨迹');

            plot3(app.ClusterAxes, [snap.RxX snap.RxX], [snap.RxY snap.RxY], ...
                [snap.SeaHeight snap.RxZ], '-', 'LineWidth', 2.0, ...
                'Color', [0.35 0.08 0.08], 'DisplayName', '接收天线杆');
            scatter3(app.ClusterAxes, snap.TxX, snap.TxY, snap.TxZ, 150, ...
                [0.04 0.32 0.82], '^', 'filled', ...
                'MarkerEdgeColor', [1 1 1], 'LineWidth', 1.2, 'DisplayName', '无人机发射端');
            scatter3(app.ClusterAxes, snap.RxX, snap.RxY, snap.RxZ, 135, ...
                [0.82 0.16 0.10], 'v', 'filled', ...
                'MarkerEdgeColor', [1 1 1], 'LineWidth', 1.2, 'DisplayName', '接收天线');

            if ~isempty(frameClusters)
                sizes = 42 + 80 * min(max(frameClusters.Power, 0), 1);
                bornMask = frameClusters.State == 1;
                deadMask = frameClusters.State == 3;
                normalMask = frameClusters.Kind == 1 & frameClusters.State == 2;
                ductMask = frameClusters.Kind == 2 & frameClusters.State == 2;
                if any(normalMask)
                    scatter3(app.ClusterAxes, frameClusters.X(normalMask), frameClusters.Y(normalMask), ...
                        frameClusters.Z(normalMask), sizes(normalMask), [0.12 0.44 0.78], 'o', ...
                        'filled', 'MarkerFaceAlpha', 0.72, 'MarkerEdgeColor', [0.04 0.18 0.32], ...
                        'DisplayName', '普通存活簇');
                end
                if any(ductMask)
                    scatter3(app.ClusterAxes, frameClusters.X(ductMask), frameClusters.Y(ductMask), ...
                        frameClusters.Z(ductMask), sizes(ductMask), [0.08 0.62 0.68], 'd', ...
                        'filled', 'MarkerFaceAlpha', 0.76, 'MarkerEdgeColor', [0.02 0.28 0.30], ...
                        'DisplayName', '波导存活簇');
                end
                if any(bornMask)
                    scatter3(app.ClusterAxes, frameClusters.X(bornMask), frameClusters.Y(bornMask), ...
                        frameClusters.Z(bornMask), sizes(bornMask) + 36, [0.10 0.72 0.32], 'p', ...
                        'filled', 'MarkerFaceAlpha', 0.92, 'MarkerEdgeColor', [1 1 1], ...
                        'LineWidth', 1.1, 'DisplayName', '新生簇');
                end
                if any(deadMask)
                    scatter3(app.ClusterAxes, frameClusters.X(deadMask), frameClusters.Y(deadMask), ...
                        frameClusters.Z(deadMask), sizes(deadMask) + 18, [0.82 0.14 0.10], 'x', ...
                        'LineWidth', 1.8, 'DisplayName', '灭亡簇');
                end
            end

            hold(app.ClusterAxes, 'off');
            grid(app.ClusterAxes, 'on');
            grid(app.ClusterAxes, 'minor');
            box(app.ClusterAxes, 'on');
            app.ClusterAxes.XLim = xLim;
            app.ClusterAxes.YLim = yLim;
            app.ClusterAxes.ZLim = zLim;
            app.ClusterAxes.GridColor = [0.58 0.66 0.74];
            app.ClusterAxes.MinorGridColor = [0.78 0.84 0.90];
            axis(app.ClusterAxes, 'vis3d');
            view(app.ClusterAxes, 38, 24);
            try
                app.ClusterAxes.Projection = 'perspective';
                camlight(app.ClusterAxes, 'headlight');
                lighting(app.ClusterAxes, 'gouraud');
            catch
            end
            xlabel(app.ClusterAxes, 'X 坐标 (m)');
            ylabel(app.ClusterAxes, 'Y 坐标 (m)');
            zlabel(app.ClusterAxes, '高度 Z (m)');
            title(app.ClusterAxes, sprintf('簇生灭地图 | 第 %d/%d 帧', ...
                snapIdx, height(snapshots)), 'FontWeight', 'bold');
            legend(app.ClusterAxes, 'Location', 'northeastoutside');

            if ~isempty(app.ClusterStatsTable) && isvalid(app.ClusterStatsTable)
                app.renderClusterStatsTable(snapshots, snapIdx);
            end
        end

        function renderClusterStatsTable(app, snapshots, snapIdx)
            if isempty(app.ClusterStatsTable) || ~isvalid(app.ClusterStatsTable) || isempty(snapshots)
                return;
            end
            n = height(snapshots);
            mark = repmat("", n, 1);
            mark(snapIdx) = ">";
            total = double(snapshots.NormalCount + snapshots.DuctCount);
            timeText = compose('%.3f', snapshots.TimeSeconds);
            app.ClusterStatsTable.ColumnName = {'当前', '帧', '时刻(s)', '生成簇数', '灭亡簇数', '总簇数'};
            app.ClusterStatsTable.ColumnWidth = {42, 46, 70, 76, 76, 66};
            app.ClusterStatsTable.Data = [cellstr(mark), ...
                num2cell((1:n).'), ...
                cellstr(timeText), ...
                num2cell(double(snapshots.BornCount)), ...
                num2cell(double(snapshots.DeadCount)), ...
                num2cell(total)];
        end

        function limits = niceRange(~, x)
            x = x(isfinite(x));
            if isempty(x)
                limits = [0 1];
                return;
            end
            xmin = min(x);
            xmax = max(x);
            if abs(xmax - xmin) < eps
                pad = max(abs(xmax) * 0.2, 0.05);
                limits = [max(0, xmin - pad), xmax + pad];
            else
                pad = 0.08 * (xmax - xmin);
                limits = [max(0, xmin - pad), xmax + pad];
            end
        end

        function styleFeatureAxes(~, ax)
            ax.FontName = 'Times New Roman';
            ax.FontSize = 11;
            ax.LineWidth = 1.0;
            ax.Box = 'on';
            ax.Color = [1 1 1];
            ax.XColor = [0 0 0];
            ax.YColor = [0 0 0];
            ax.GridColor = [0.72 0.72 0.72];
            ax.MinorGridColor = [0.86 0.86 0.86];
            ax.XGrid = 'on';
            ax.YGrid = 'on';
            ax.XMinorGrid = 'on';
            ax.YMinorGrid = 'on';
            ax.GridAlpha = 0.55;
            ax.MinorGridAlpha = 0.22;
            ax.TickDir = 'in';
        end

        function plotPaperCdf(~, ax, values, color, marker, labelText)
            values = sort(values(isfinite(values)));
            if isempty(values)
                return;
            end
            y = (1:numel(values)) ./ numel(values);
            [xu, ~, ic] = unique(values);
            yu = accumarray(ic(:), y(:), [], @max);
            hold(ax, 'on');
            if numel(xu) >= 4
                xq = linspace(min(xu), max(xu), 240);
                yq = interp1(xu, yu, xq, 'pchip');
                yq = min(max(yq, 0), 1);
                xPlot = [0, xq];
                yPlot = [0, yq];
                plot(ax, xPlot, yPlot, '-', 'LineWidth', 1.6, ...
                    'Color', color, 'DisplayName', labelText);
            else
                plot(ax, [0; xu], [0; yu], '-', 'LineWidth', 1.6, ...
                    'Color', color, 'DisplayName', labelText);
            end
            markerY = linspace(0.08, 1.0, min(15, max(4, numel(xu))));
            markerX = interp1([0; yu], [0; xu], markerY, 'linear', 'extrap');
            markerX = min(max(markerX, 0), max(xu));
            plot(ax, markerX, markerY, marker, ...
                'LineStyle', 'none', 'MarkerSize', 4.2, ...
                'MarkerFaceColor', [1 1 1], ...
                'MarkerEdgeColor', color, 'LineWidth', 1.0, ...
                'DisplayName', string(labelText) + " samples");
            hold(ax, 'off');
            ylim(ax, [0 1]);
            legend(ax, 'Location', 'southeast', 'Box', 'on');
        end

        function limits = paperCdfRange(~, values, fallbackMax)
            values = values(isfinite(values));
            if isempty(values)
                limits = [0 fallbackMax];
                return;
            end
            hi = max(values);
            if hi <= 0
                hi = fallbackMax;
            end
            limits = [0 hi * 1.05];
        end

        function styleBlueWhiteAxes(~, ax)
            ax.FontName = 'Times New Roman';
            ax.FontSize = 11;
            ax.LineWidth = 1.0;
            ax.Box = 'on';
            ax.Color = [0.965 0.982 1.000];
            ax.XColor = [0.10 0.22 0.36];
            ax.YColor = [0.10 0.22 0.36];
            ax.GridColor = [0.35 0.58 0.86];
            ax.MinorGridColor = [0.62 0.78 0.94];
            ax.XGrid = 'on';
            ax.YGrid = 'on';
            ax.XMinorGrid = 'on';
            ax.YMinorGrid = 'on';
            ax.GridAlpha = 0.18;
            ax.MinorGridAlpha = 0.08;
            ax.TickDir = 'out';
        end

        function cmap = blueWhiteColormap(~, n)
            if nargin < 2 || isempty(n)
                n = 256;
            end
            anchors = [ ...
                1.00 1.00 1.00; ...
                0.78 0.90 1.00; ...
                0.32 0.62 0.92; ...
                0.02 0.20 0.55];
            xi = linspace(0, 1, size(anchors, 1));
            xq = linspace(0, 1, n);
            cmap = interp1(xi, anchors, xq, 'pchip');
            cmap = min(max(cmap, 0), 1);
        end

        function cmap = paperAcfColormap(~, n)
            if nargin < 2 || isempty(n)
                n = 256;
            end
            anchors = [ ...
                0.20 0.12 0.62; ...
                0.16 0.30 0.95; ...
                0.04 0.72 0.86; ...
                0.32 0.78 0.40; ...
                1.00 0.88 0.10];
            xi = linspace(0, 1, size(anchors, 1));
            xq = linspace(0, 1, n);
            cmap = interp1(xi, anchors, xq, 'pchip');
            cmap = min(max(cmap, 0), 1);
        end

        function resizeSidebarContent(~, sidePanel, sideContent, contentHeight)
            if isempty(sidePanel) || isempty(sideContent) || ~isvalid(sidePanel) || ~isvalid(sideContent)
                return;
            end
            try
                panelPos = sidePanel.InnerPosition;
            catch
                panelPos = sidePanel.Position;
            end
            contentWidth = max(320, panelPos(3) - 4);
            sideContent.Position = [1 1 contentWidth contentHeight];
        end

        function [HClean, DClean, validCount] = cleanChannelDataForFeatures(app)
            rows = min(size(app.HMat, 1), size(app.DMat, 1));
            cols = min([size(app.HMat, 2), size(app.DMat, 2), 80]);
            HClean = zeros(rows, cols);
            DClean = zeros(rows, cols);
            validCount = zeros(rows, 1);
            for t = 1:rows
                h = app.HMat(t, :);
                d = app.DMat(t, :);
                jointValid = isfinite(real(h)) & isfinite(imag(h)) & abs(h) > 0 & ...
                    isfinite(d) & d > 0 & d < 1;
                hv = h(jointValid);
                dv = d(jointValid);
                takeLen = min([numel(hv), numel(dv), cols]);
                validCount(t) = takeLen;
                if takeLen > 0
                    HClean(t, 1:takeLen) = hv(1:takeLen);
                    DClean(t, 1:takeLen) = dv(1:takeLen);
                end
            end
        end

        function rmsDelayUs = computeRmsDelaySpreadUs(~, HClean, DClean)
            rows = size(HClean, 1);
            rmsDelayUs = nan(rows, 1);
            for t = 1:rows
                valid = HClean(t, :) ~= 0 & DClean(t, :) > 0 & DClean(t, :) < 1;
                if ~any(valid)
                    continue;
                end
                h = HClean(t, valid);
                d = DClean(t, valid);
                p = abs(h).^2;
                pSum = sum(p);
                meanDelay = sum(p .* d) / max(pSum, eps);
                secondMoment = sum(p .* (d.^2)) / max(pSum, eps);
                rmsDelayUs(t) = sqrt(max(0, secondMoment - meanDelay.^2)) * 1e6;
            end
        end

        function cirGrid = buildInstantaneousCirGrid(~, HMat, DMat)
            rows = min(size(HMat, 1), size(DMat, 1));
            cols = min(size(HMat, 2), size(DMat, 2));
            nDelay = 512;
            cirGrid = complex(zeros(rows, nDelay));
            if rows < 1 || cols < 1
                return;
            end
            HUse = HMat(1:rows, 1:cols);
            DUse = DMat(1:rows, 1:cols);
            validDelay = DUse(isfinite(DUse) & DUse >= 0 & DUse < 1);
            if isempty(validDelay)
                return;
            end
            maxDelay = max(validDelay(:));
            if ~isfinite(maxDelay) || maxDelay <= 0
                maxDelay = eps;
            end
            for t = 1:rows
                h = HUse(t, :);
                d = DUse(t, :);
                valid = isfinite(real(h)) & isfinite(imag(h)) & abs(h) > 0 & ...
                    isfinite(d) & d >= 0 & d <= maxDelay;
                if ~any(valid)
                    continue;
                end
                bins = round(d(valid) ./ maxDelay .* (nDelay - 1)) + 1;
                bins = min(max(bins, 1), nDelay);
                hv = h(valid);
                for k = 1:numel(bins)
                    cirGrid(t, bins(k)) = cirGrid(t, bins(k)) + hv(k);
                end
            end
        end

        function siSeconds = computeStationarityIntervalSeconds(app, HClean, DClean, f_s)
            %#ok<INUSD>
            cirGrid = app.buildInstantaneousCirGrid(HClean, DClean);
            rows = size(cirGrid, 1);
            if rows < 8
                siSeconds = [];
                return;
            end
            windowN = min(8, rows);
            spreadRows = rows - windowN + 1;
            if spreadRows < 2
                siSeconds = [];
                return;
            end
            fNorm = linspace(-0.5, 0.5, windowN).';
            dopplerSpread = nan(spreadRows, 1);
            for k = 1:spreadRows
                seg = cirGrid(k:k + windowN - 1, :);
                spec = fftshift(fft(seg, [], 1), 1);
                p = sum(abs(spec).^2, 2);
                pSum = sum(p);
                if pSum <= eps
                    continue;
                end
                fMean = sum(fNorm .* p) / pSum;
                dopplerSpread(k) = sqrt(max(0, sum(((fNorm - fMean).^2) .* p) / pSum));
            end
            eta = 0.10;
            startCount = spreadRows - 1;
            dt = 0.2 / max(spreadRows - 1, 1);
            siSeconds = nan(startCount, 1);
            for k = 1:startCount
                ref = dopplerSpread(k);
                if ~isfinite(ref)
                    continue;
                end
                lastEps = 0;
                siSeconds(k) = (spreadRows - k) * dt;
                for lag = 1:(spreadRows - k)
                    cur = dopplerSpread(k + lag);
                    if ~isfinite(cur)
                        continue;
                    end
                    epsVal = abs(cur - ref) / max(abs(cur), eps);
                    if epsVal >= eta
                        if lag == 1 || abs(epsVal - lastEps) < eps
                            frac = 1;
                        else
                            frac = (eta - lastEps) / (epsVal - lastEps);
                            frac = min(max(frac, 0), 1);
                        end
                        siSeconds(k) = max(0.20 * dt, (lag - 1 + frac) * dt);
                        break;
                    end
                    lastEps = epsVal;
                end
            end
        end

        function plotTrajectoryAxes(app)
            if isempty(app.TrajectoryAxes) || ~isvalid(app.TrajectoryAxes)
                return;
            end
            hasR = ~isempty(app.RTrack) && size(app.RTrack, 2) == 3;
            hasT = ~isempty(app.TTrack) && size(app.TTrack, 2) == 3;
            if ~hasR && ~hasT
                title(app.TrajectoryAxes, 'Tx/Rx 3D Trajectory - receive track first');
                xlabel(app.TrajectoryAxes, 'X (m)');
                ylabel(app.TrajectoryAxes, 'Y (m)');
                zlabel(app.TrajectoryAxes, 'Z (m)');
                app.styleFeatureAxes(app.TrajectoryAxes);
                view(app.TrajectoryAxes, 3);
                return;
            end
            hold(app.TrajectoryAxes, 'on');
            if hasT
                plot3(app.TrajectoryAxes, app.TTrack(:, 1), app.TTrack(:, 2), app.TTrack(:, 3), ...
                    'LineWidth', 3.0, 'Color', [0.05 0.32 0.62], 'DisplayName', 'Tx trajectory');
                scatter3(app.TrajectoryAxes, app.TTrack(1, 1), app.TTrack(1, 2), app.TTrack(1, 3), ...
                    76, [0.12 0.62 0.40], 'filled', 'MarkerEdgeColor', [1 1 1], ...
                    'LineWidth', 1.0, 'DisplayName', 'Tx start');
                scatter3(app.TrajectoryAxes, app.TTrack(end, 1), app.TTrack(end, 2), app.TTrack(end, 3), ...
                    76, [0.95 0.58 0.12], 'filled', 'MarkerEdgeColor', [1 1 1], ...
                    'LineWidth', 1.0, 'DisplayName', 'Tx end');
            end
            if hasR
                plot3(app.TrajectoryAxes, app.RTrack(:, 1), app.RTrack(:, 2), app.RTrack(:, 3), ...
                    'LineWidth', 3.0, 'Color', [0.68 0.14 0.12], 'DisplayName', 'Rx trajectory');
                scatter3(app.TrajectoryAxes, app.RTrack(1, 1), app.RTrack(1, 2), app.RTrack(1, 3), ...
                    76, [0.12 0.62 0.40], 'filled', 'MarkerEdgeColor', [1 1 1], ...
                    'LineWidth', 1.0, 'DisplayName', 'Rx start');
                scatter3(app.TrajectoryAxes, app.RTrack(end, 1), app.RTrack(end, 2), app.RTrack(end, 3), ...
                    76, [0.95 0.58 0.12], 'filled', 'MarkerEdgeColor', [1 1 1], ...
                    'LineWidth', 1.0, 'DisplayName', 'Rx end');
            end
            hold(app.TrajectoryAxes, 'off');
            app.styleFeatureAxes(app.TrajectoryAxes);
            axis(app.TrajectoryAxes, 'equal');
            view(app.TrajectoryAxes, 36, 24);
            legend(app.TrajectoryAxes, 'Location', 'northeastoutside');
            xlabel(app.TrajectoryAxes, 'X (m)');
            ylabel(app.TrajectoryAxes, 'Y (m)');
            zlabel(app.TrajectoryAxes, 'Z (m)');
            title(app.TrajectoryAxes, 'Tx/Rx 3D Trajectory', 'FontWeight', 'bold');
        end

        function styleSidebarControls(app)
            mainButtons = [app.SendConfigButton, app.ReceiveHdButton, ...
                app.RunPsConvButton, app.RunPlConvButton, app.PlSelfTestButton, ...
                app.RunBenchmarkButton, app.PrevPageButton, app.NextPageButton, ...
                app.ConnectButton, app.RefreshButton, app.EthConnectButton, ...
                app.EthReceiveHdButton, app.EthReceiveClusterButton, ...
                app.EthRunPsConvButton, app.EthRunPlConvButton];
            for k = 1:numel(mainButtons)
                if isempty(mainButtons(k)) || ~isvalid(mainButtons(k))
                    continue;
                end
                mainButtons(k).FontWeight = 'bold';
                mainButtons(k).FontSize = 12;
            end

            app.SendConfigButton.BackgroundColor = [0.145 0.380 0.620];
            app.ReceiveHdButton.BackgroundColor = [0.145 0.380 0.620];
            app.RunPsConvButton.BackgroundColor = [0.135 0.510 0.375];
            app.RunPlConvButton.BackgroundColor = [0.135 0.510 0.375];
            app.PlSelfTestButton.BackgroundColor = [0.700 0.430 0.145];
            app.RunBenchmarkButton.BackgroundColor = [0.390 0.365 0.680];
            app.ConnectButton.BackgroundColor = [0.165 0.315 0.500];
            app.EthReceiveClusterButton.BackgroundColor = [0.145 0.380 0.620];
            app.RefreshButton.BackgroundColor = [0.720 0.765 0.830];
            app.PrevPageButton.BackgroundColor = [0.720 0.765 0.830];
            app.NextPageButton.BackgroundColor = [0.720 0.765 0.830];

            coloredButtons = [app.SendConfigButton, app.ReceiveHdButton, ...
                app.RunPsConvButton, app.RunPlConvButton, app.PlSelfTestButton, ...
                app.RunBenchmarkButton, app.ConnectButton, app.EthConnectButton, ...
                app.EthReceiveHdButton, app.EthReceiveClusterButton, ...
                app.EthRunPsConvButton, app.EthRunPlConvButton];
            for k = 1:numel(coloredButtons)
                if isprop(coloredButtons(k), 'FontColor')
                    coloredButtons(k).FontColor = [1 1 1];
                end
            end

            inputControls = [app.RpField, app.LeField, app.SrField, app.RvField, ...
                app.TvField, app.TpField, app.ColsField, app.Nc0Field, ...
                app.FcField, app.SpsField, app.BitCountField, app.ErrorCountField];
            for k = 1:numel(inputControls)
                inputControls(k).BackgroundColor = [0.972 0.978 0.988];
                inputControls(k).FontSize = 11;
            end

            textControls = [app.StatusField, app.ModeField, app.PageField, app.BerField];
            for k = 1:numel(textControls)
                textControls(k).BackgroundColor = [0.972 0.978 0.988];
                textControls(k).FontSize = 11;
            end

            app.PortDropDown.BackgroundColor = [0.972 0.978 0.988];
            app.BaudDropDown.BackgroundColor = [0.972 0.978 0.988];
            app.PlMetricArea.BackgroundColor = [0.972 0.978 0.988];
            app.LogArea.BackgroundColor = [0.972 0.978 0.988];
            app.PlMetricArea.FontName = 'Consolas';
            app.LogArea.FontName = 'Consolas';
        end

        function renderConvolutionPage(app)
            cla(app.WaveAxes);
            cla(app.LevelAxes);
            if isempty(app.ConvX) || isempty(app.ConvYReal)
                title(app.WaveAxes, 'Run PS or PL convolution first');
                title(app.LevelAxes, 'Run PS or PL convolution first');
                return;
            end
            x = app.ConvX(:);
            y = complex(app.ConvYReal(:), app.ConvYImag(:));
            if app.SnapshotCount <= 0
                app.SnapshotCount = 1;
            end
            if app.SamplesPerSnapshot <= 0
                app.SamplesPerSnapshot = max(1, floor(numel(x) / app.SnapshotCount));
            end
            convPages = max(1, app.SnapshotCount);

            snap = min(max(1, app.CurrentPage), convPages);
            samples = app.SamplesPerSnapshot;
            xStart = (snap - 1) * samples + 1;
            xEnd = min(snap * samples, numel(x));
            hold(app.WaveAxes, 'on');
            if xStart <= numel(x)
                localN = 0:(xEnd - xStart);
                stairs(app.WaveAxes, localN, x(xStart:xEnd), ...
                    'LineWidth', 1.1, 'DisplayName', 'x[n]');
                if numel(app.ConvYIndex) == numel(y)
                    yMask = app.ConvYIndex >= (xStart - 1) & app.ConvYIndex <= (xEnd - 1);
                    yN = app.ConvYIndex(yMask) - (xStart - 1);
                    ySeg = y(yMask);
                else
                    yStart = min(max(1, xStart), numel(y));
                    yEnd = min(max(yStart, xEnd), numel(y));
                    yN = 0:(yEnd - yStart);
                    ySeg = y(yStart:yEnd);
                end
                if ~isempty(ySeg)
                    plot(app.WaveAxes, yN, real(ySeg), 'LineWidth', 1.0, 'DisplayName', 'real(y)');
                    plot(app.WaveAxes, yN, abs(ySeg), '--', 'LineWidth', 1.0, 'DisplayName', '|y|');
                end
            end
            hold(app.WaveAxes, 'off');
            grid(app.WaveAxes, 'on');
            xlabel(app.WaveAxes, 'Sample inside snapshot');
            ylabel(app.WaveAxes, 'Amplitude');
            title(app.WaveAxes, sprintf('%s convolution output, snapshot %d/%d', ...
                app.CurrentConvMode, snap, convPages));
            legend(app.WaveAxes, 'Location', 'best');

            if isempty(app.TxLevel) || isempty(app.RxNorm)
                return;
            end
            symPerSnap = max(1, app.SymbolsPerSnapshot);
            symStart = (snap - 1) * symPerSnap + 1;
            symEnd = min(snap * symPerSnap, numel(app.TxLevel));
            if symStart > numel(app.TxLevel)
                return;
            end
            localSym = 0:(symEnd - symStart);
            txSeg = app.TxLevel(symStart:symEnd);
            rxSeg = app.RxNorm(symStart:symEnd);
            txBitSeg = app.TxBit(symStart:symEnd);
            rxBitSeg = app.RxBit(symStart:symEnd);
            valid = isfinite(rxSeg);
            pageErr = sum(rxBitSeg(valid) ~= txBitSeg(valid));
            pageBits = sum(valid);
            if pageBits > 0
                pageBer = pageErr / pageBits;
            else
                pageBer = NaN;
            end
            hold(app.LevelAxes, 'on');
            stairs(app.LevelAxes, localSym, txSeg, 'LineWidth', 1.3, 'DisplayName', 'TX level');
            plot(app.LevelAxes, localSym, rxSeg, 'o-', 'LineWidth', 1.0, 'DisplayName', 'RX equalized level');
            stairs(app.LevelAxes, localSym, double(rxBitSeg) + 1.15, ...
                'LineWidth', 1.0, 'DisplayName', 'Recovered bit');
            yline(app.LevelAxes, 0.5, '--', 'Decision', 'HandleVisibility', 'off');
            hold(app.LevelAxes, 'off');
            grid(app.LevelAxes, 'on');
            xlabel(app.LevelAxes, 'Symbol inside snapshot');
            ylabel(app.LevelAxes, 'Level / recovered bit');
            title(app.LevelAxes, sprintf('Sampling recovery, page BER=%.4g (%d/%d)', ...
                pageBer, pageErr, pageBits));
            legend(app.LevelAxes, 'Location', 'best');
        end

        function renderBenchmarkPage(app)
            if isempty(app.TrigBenchAxes) || isempty(app.ConvBenchAxes) || ...
                    isempty(app.SpeedupAxes) || isempty(app.BenchmarkTable) || ...
                    ~isvalid(app.TrigBenchAxes) || ~isvalid(app.ConvBenchAxes) || ...
                    ~isvalid(app.SpeedupAxes) || ~isvalid(app.BenchmarkTable)
                return;
            end

            cla(app.TrigBenchAxes);
            cla(app.ConvBenchAxes);
            cla(app.SpeedupAxes);
            rows = cell(0, 2);
            hasTrig = isfield(app.BenchmarkData, 'trig');
            hasConv = isfield(app.BenchmarkData, 'conv');

            trigSwCycles = NaN;
            trigCordicCycles = NaN;
            trigSpeedup = NaN;
            trigMaxErr = NaN;
            convSwCycles = NaN;
            convPlCycles = NaN;
            convSpeedup = NaN;
            convMaxErr = NaN;
            convRmse = NaN;
            convNmseDb = NaN;

            if hasTrig
                trig = app.BenchmarkData.trig;
                if isfield(app.BenchmarkData, 'trig_detail')
                    trigDetail = app.BenchmarkData.trig_detail;
                else
                    trigDetail = struct();
                end
                trigSwCycles = app.getStructValue(trig, 'sw_cycles', NaN);
                trigCordicCycles = app.getStructValue(trig, 'cordic_cycles', NaN);
                trigSpeedup = app.getStructValue(trig, 'speedup', NaN);
                if ~isfinite(trigSpeedup) && isfinite(trigSwCycles) && isfinite(trigCordicCycles) && trigCordicCycles > 0
                    trigSpeedup = trigSwCycles / trigCordicCycles;
                end
                trigMaxErr = app.getStructValue(trig, 'max_err', NaN);
                trigCount = app.getStructValue(trig, 'count', NaN);

                rows(end + 1, :) = {'Trig angles', app.formatBenchmarkValue(trigCount)};
                rows(end + 1, :) = {'libm sin/cos cycles', app.formatBenchmarkValue(trigSwCycles)};
                rows(end + 1, :) = {'CORDIC cycles', app.formatBenchmarkValue(trigCordicCycles)};
                rows(end + 1, :) = {'CORDIC speedup', sprintf('%.2fx', trigSpeedup)};
                rows(end + 1, :) = {'CORDIC max error', app.formatBenchmarkValue(trigMaxErr)};
                rows(end + 1, :) = {'CORDIC raw DMA cycles', app.formatBenchmarkValue(app.getStructValue(trigDetail, 'cordic_raw_cycles', NaN))};
                rows(end + 1, :) = {'CORDIC raw max error', app.formatBenchmarkValue(app.getStructValue(trigDetail, 'cordic_raw_max_err', NaN))};
                rows(end + 1, :) = {'CORDIC DMA batches', app.formatBenchmarkValue(app.getStructValue(trig, 'hw_used', NaN))};
                rows(end + 1, :) = {'CORDIC fallback count', app.formatBenchmarkValue(app.getStructValue(trig, 'sw_fallback', NaN))};
                rows(end + 1, :) = {'CORDIC MM2S timeout', app.formatBenchmarkValue(app.getStructValue(trig, 'mm2s_to', NaN))};
                rows(end + 1, :) = {'CORDIC S2MM timeout', app.formatBenchmarkValue(app.getStructValue(trig, 's2mm_to', NaN))};
            end

            if hasConv
                conv = app.BenchmarkData.conv;
                convSwCycles = app.getStructValue(conv, 'sw_cycles', NaN);
                convPlCycles = app.getStructValue(conv, 'pl_cycles', NaN);
                convSpeedup = app.getStructValue(conv, 'speedup', NaN);
                if ~isfinite(convSpeedup) && isfinite(convSwCycles) && isfinite(convPlCycles) && convPlCycles > 0
                    convSpeedup = convSwCycles / convPlCycles;
                end
                convMaxErr = app.getStructValue(conv, 'max_abs_err', NaN);
                convRmse = app.getStructValue(conv, 'rmse', NaN);
                convNmseDb = app.getStructValue(conv, 'nmse_db', NaN);
                snapshots = app.getStructValue(conv, 'snapshots', NaN);
                paths = app.getStructValue(conv, 'paths', NaN);

                rows(end + 1, :) = {'Conv snapshots', app.formatBenchmarkValue(snapshots)};
                rows(end + 1, :) = {'Conv paths', app.formatBenchmarkValue(paths)};
                rows(end + 1, :) = {'Conv x_len', app.formatBenchmarkValue(app.getStructValue(conv, 'x_len', NaN))};
                rows(end + 1, :) = {'Conv y_len', app.formatBenchmarkValue(app.getStructValue(conv, 'y_len', NaN))};
                rows(end + 1, :) = {'Software/PS conv cycles', app.formatBenchmarkValue(convSwCycles)};
                rows(end + 1, :) = {'PL conv cycles', app.formatBenchmarkValue(convPlCycles)};
                rows(end + 1, :) = {'PL conv speedup', sprintf('%.2fx', convSpeedup)};
                rows(end + 1, :) = {'Conv max abs error', app.formatBenchmarkValue(convMaxErr)};
                rows(end + 1, :) = {'Conv RMSE', app.formatBenchmarkValue(convRmse)};
                rows(end + 1, :) = {'Conv NMSE dB', app.formatBenchmarkValue(convNmseDb)};
                rows(end + 1, :) = {'SW used paths', app.formatBenchmarkValue(app.getStructValue(conv, 'sw_used_paths', NaN))};
                rows(end + 1, :) = {'PL used paths', app.formatBenchmarkValue(app.getStructValue(conv, 'pl_used_paths', NaN))};
                rows(end + 1, :) = {'PL pack cycles', app.formatBenchmarkValue(app.getStructValue(conv, 'pack_cycles', NaN))};
                rows(end + 1, :) = {'PL DMA setup cycles', app.formatBenchmarkValue(app.getStructValue(conv, 'dma_setup_cycles', NaN))};
                rows(end + 1, :) = {'PL DMA/core wait cycles', app.formatBenchmarkValue(app.getStructValue(conv, 'dma_wait_cycles', NaN))};
                rows(end + 1, :) = {'PL unpack cycles', app.formatBenchmarkValue(app.getStructValue(conv, 'unpack_cycles', NaN))};
                rows(end + 1, :) = {'PL inner measured cycles', app.formatBenchmarkValue(app.getStructValue(conv, 'pl_inner_cycles', NaN))};
                rows(end + 1, :) = {'PL clipped delay paths', app.formatBenchmarkValue(app.getStructValue(conv, 'clipped_delay_paths', NaN))};
                rows(end + 1, :) = {'PL max delay samples', app.formatBenchmarkValue(app.getStructValue(conv, 'max_delay', NaN))};
            end

            cycleValues = [trigSwCycles; trigCordicCycles; convSwCycles; convPlCycles];
            cycleLabels = {'libm sin/cos', 'CORDIC', 'Software conv', 'PL conv'};
            cycleColors = [0.250 0.430 0.680; 0.060 0.590 0.460; 0.415 0.350 0.690; 0.690 0.360 0.160];
            if any(isfinite(cycleValues))
                app.drawCycleBars(app.TrigBenchAxes, cycleValues, cycleLabels, cycleColors);
                title(app.TrigBenchAxes, 'Same-batch cycle cost');
            else
                title(app.TrigBenchAxes, 'Same-batch cycle cost');
                xlabel(app.TrigBenchAxes, 'Cycles for the same batch');
                app.TrigBenchAxes.YTick = [];
                app.styleFeatureAxes(app.TrigBenchAxes);
            end

            speedValues = [trigSpeedup; convSpeedup];
            speedLabels = {'CORDIC / libm', 'PL / Software'};
            speedColors = [0.060 0.590 0.460; 0.690 0.360 0.160];
            if any(isfinite(speedValues) & speedValues > 0)
                app.drawSpeedupBars(app.ConvBenchAxes, speedValues, speedLabels, speedColors);
                title(app.ConvBenchAxes, 'Acceleration ratio');
            else
                title(app.ConvBenchAxes, 'Acceleration ratio');
                ylabel(app.ConvBenchAxes, 'Speedup (x)');
                app.ConvBenchAxes.XTick = [];
                app.styleFeatureAxes(app.ConvBenchAxes);
            end

            errorValues = [trigMaxErr; convMaxErr; convRmse];
            errorLabels = {'Trig max', 'Conv max', 'Conv RMSE'};
            errorColors = [0.060 0.590 0.460; 0.690 0.360 0.160; 0.415 0.350 0.690];
            if any(isfinite(errorValues) & errorValues > 0)
                app.drawErrorBars(app.SpeedupAxes, errorValues, errorLabels, errorColors);
                title(app.SpeedupAxes, 'Numerical error');
            else
                axis(app.SpeedupAxes, 'off');
                title(app.SpeedupAxes, 'Numerical error');
                text(app.SpeedupAxes, 0.08, 0.55, "Run benchmark to show speed and error.", ...
                    'Units', 'normalized', 'FontName', 'Consolas', ...
                    'FontSize', 12, 'FontWeight', 'bold', ...
                    'Color', [0.080 0.120 0.170]);
            end

            if isfield(app.BenchmarkData, 'conv_error')
                rows(end + 1, :) = {'Conv benchmark error', app.BenchmarkData.conv_error};
            end
            if isempty(rows)
                rows = {'Status', 'No benchmark data yet'};
            end
            app.BenchmarkTable.ColumnName = {'Metric', 'Value'};
            app.BenchmarkTable.ColumnWidth = {190, 'auto'};
            app.BenchmarkTable.Data = rows;
        end

        function localDemoButtonPushed(app, ~)
            sps = max(1, round(app.SpsField.Value));
            numSymbols = 256;
            bits = zeros(numSymbols, 1);
            lfsr = uint16(hex2dec('A5'));
            for k = 1:numSymbols
                bits(k) = double(bitand(lfsr, 1));
                feedback = bitxor(bitxor(bitget(lfsr, 1), bitget(lfsr, 3)), ...
                    bitxor(bitget(lfsr, 4), bitget(lfsr, 5)));
                lfsr = bitor(bitshift(lfsr, -1), bitshift(uint16(feedback), 7));
            end
            x = repelem(bits, sps);
            h = [0.82 + 0.00i, 0.28 - 0.18i, -0.16 + 0.11i, ...
                0.10 + 0.07i, -0.06 - 0.04i, 0.04 + 0.03i];
            d = [0, 3, 9, 17, 31, 46];
            y = complex(zeros(numel(x) + max(d), 1));
            for l = 1:numel(h)
                y(1 + d(l):d(l) + numel(x)) = y(1 + d(l):d(l) + numel(x)) + h(l) * x;
            end
            app.resetConvBuffers("LOCAL");
            app.ConvX = x;
            app.ConvYReal = real(y);
            app.ConvYImag = imag(y);
            app.ConvYIndex = [];
            app.SnapshotCount = 4;
            app.SamplesPerSnapshot = numel(x) / app.SnapshotCount;
            app.TotalPages = 4;
            app.demodulateCurrentResult();
            app.TabGroup.SelectedTab = app.ConvTab;
        end

        function buildElfButtonPushed(app, ~)
            script = 'C:\Users\minga\Desktop\MS\0507_all\system_ax7z100_new\project_1\vitis\build_and_download_uavtest2_elf_only.ps1';
            app.runPowerShellScript(script, "Build C and download ELF");
        end

        function buildHwButtonPushed(app, ~)
            script = 'C:\Users\minga\Desktop\MS\0507_all\system_ax7z100_new\project_1\vitis\build_hw_update_vitis_download.ps1';
            app.runPowerShellScript(script, "Build hardware, update Vitis, download");
        end

        function runPowerShellScript(app, script, label)
            app.StatusField.Value = label + " running";
            app.appendLog("RUN: " + script);
            cmd = sprintf('powershell -ExecutionPolicy Bypass -File "%s"', script);
            [status, out] = system(cmd);
            outLines = splitlines(string(out));
            for k = 1:numel(outLines)
                if strlength(strtrim(outLines(k))) > 0
                    app.appendLog(outLines(k));
                end
            end
            if status == 0
                app.StatusField.Value = label + " done";
            else
                app.StatusField.Value = label + " failed";
            end
            app.flushLogView();
        end

        function createComponents(app)
            pathToApp = fileparts(mfilename('fullpath'));
            app.OutputDir = app.resolveOutputDir(pathToApp);
            app.UIFigure = uifigure('Visible', 'off');
            app.UIFigure.Position = [50 35 1460 980];
            app.UIFigure.Name = 'UAV Channel Simulator';
            app.UIFigure.Color = [0.925 0.940 0.958];
            app.UIFigure.Scrollable = 'on';

            root = uigridlayout(app.UIFigure, [2 2]);
            root.RowHeight = {102, '1x'};
            root.ColumnWidth = {380, '1x'};
            root.Padding = [18 16 18 18];
            root.RowSpacing = 12;
            root.ColumnSpacing = 14;
            root.BackgroundColor = [0.925 0.940 0.958];

            header = uipanel(root, 'BorderType', 'none', 'BackgroundColor', [0.055 0.105 0.160]);
            header.Layout.Row = 1;
            header.Layout.Column = [1 2];
            headerGrid = uigridlayout(header, [2 3]);
            headerGrid.RowHeight = {'1x', 'fit'};
            headerGrid.ColumnWidth = {118, '1x', 118};
            headerGrid.Padding = [22 10 22 10];
            headerGrid.RowSpacing = 0;
            headerGrid.ColumnSpacing = 18;
            headerGrid.BackgroundColor = [0.055 0.105 0.160];

            logoPanel = uipanel(headerGrid, 'BorderType', 'line', ...
                'HighlightColor', [0.240 0.330 0.430], ...
                'BackgroundColor', [0.090 0.150 0.215]);
            logoPanel.Layout.Row = [1 2];
            logoPanel.Layout.Column = 1;
            logoGrid = uigridlayout(logoPanel, [1 1]);
            logoGrid.Padding = [10 8 10 8];
            logoGrid.BackgroundColor = [0.090 0.150 0.215];
            logo = uiimage(logoGrid);
            logoPath = fullfile(pathToApp, ...
                'd973caa6f84b2f5c079e611861a5c21d.png');
            if isfile(logoPath)
                logo.ImageSource = logoPath;
            end
            logo.ScaleMethod = 'fit';

            titleLabel = uilabel(headerGrid);
            titleLabel.Text = '海上/陆地无人机信道模拟与 PL 卷积验证';
            titleLabel.FontSize = 27;
            titleLabel.FontWeight = 'bold';
            titleLabel.FontColor = [0.975 0.985 1.000];
            titleLabel.HorizontalAlignment = 'center';
            titleLabel.Layout.Row = 1;
            titleLabel.Layout.Column = 2;

            subTitle = uilabel(headerGrid);
            subTitle.Text = '山东大学 | H/D 接收、典型信道特性、PS/PL 卷积输出与采样恢复';
            subTitle.FontSize = 12;
            subTitle.FontColor = [0.760 0.845 0.910];
            subTitle.HorizontalAlignment = 'center';
            subTitle.Layout.Row = 2;
            subTitle.Layout.Column = 2;

            sidePanel = uipanel(root, 'Title', '控制与状态', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.945 0.958 0.975], ...
                'BorderType', 'none');
            if isprop(sidePanel, 'Scrollable')
                sidePanel.Scrollable = 'on';
            end
            if isprop(sidePanel, 'AutoResizeChildren')
                sidePanel.AutoResizeChildren = 'off';
            end
            sidePanel.Layout.Row = 2;
            sidePanel.Layout.Column = 1;
            sidebarContentHeight = 1500;
            sideContent = uipanel(sidePanel, 'BorderType', 'none', ...
                'BackgroundColor', [0.945 0.958 0.975], ...
                'Position', [1 1 350 sidebarContentHeight]);
            sidePanel.SizeChangedFcn = @(~, ~)app.resizeSidebarContent(sidePanel, sideContent, sidebarContentHeight);
            app.resizeSidebarContent(sidePanel, sideContent, sidebarContentHeight);

            sideGrid = uigridlayout(sideContent, [9 1]);
            sideGrid.RowHeight = {92, 196, 404, 142, 68, 110, 82, 112, '1x'};
            sideGrid.Padding = [14 12 14 12];
            sideGrid.RowSpacing = 8;

            serialPanel = uipanel(sideGrid, 'Title', '串口连接', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            serialPanel.Layout.Row = 1;
            serialGrid = uigridlayout(serialPanel, [2 3]);
            serialGrid.RowHeight = {'fit', 'fit'};
            serialGrid.ColumnWidth = {48, '1x', 76};
            serialGrid.Padding = [10 8 10 8];
            serialGrid.RowSpacing = 8;
            serialGrid.ColumnSpacing = 8;

            uilabel(serialGrid, 'Text', 'Port', 'FontWeight', 'bold');
            app.PortDropDown = uidropdown(serialGrid);
            app.RefreshButton = uibutton(serialGrid, 'push', 'Text', 'Refresh', ...
                'ButtonPushedFcn', @(~, e)app.refreshPorts());
            uilabel(serialGrid, 'Text', 'Baud', 'FontWeight', 'bold');
            app.BaudDropDown = uidropdown(serialGrid, 'Items', {'9600', '115200'}, 'Value', '115200');
            app.ConnectButton = uibutton(serialGrid, 'push', 'Text', 'Connect', ...
                'ButtonPushedFcn', @(~, e)app.connectButtonPushed(e));

            paramPanel = uipanel(sideGrid, 'Title', '信道参数', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            paramPanel.Layout.Row = 2;
            paramGrid = uigridlayout(paramPanel, [5 4]);
            paramGrid.RowHeight = repmat({'1x'}, 1, 5);
            paramGrid.ColumnWidth = {46, '1x', 48, '1x'};
            paramGrid.Padding = [12 10 12 10];
            paramGrid.RowSpacing = 9;
            paramGrid.ColumnSpacing = 9;

            labels = {'rp', 'le', 'sr', 'rv', 'tv', 'tp', 'cols', 'Nc0', 'fc', 'sps'};
            defaults = [3, 20, 2, 1, 5, 4, 80, 20, 250000000, 8];
            fields = {'RpField', 'LeField', 'SrField', 'RvField', 'TvField', ...
                'TpField', 'ColsField', 'Nc0Field', 'FcField', 'SpsField'};
            for k = 1:numel(labels)
                row = floor((k - 1) / 2) + 1;
                col = mod(k - 1, 2) * 2 + 1;
                lab = uilabel(paramGrid, 'Text', labels{k}, 'FontWeight', 'bold');
                lab.Layout.Row = row;
                lab.Layout.Column = col;
                app.(fields{k}) = uieditfield(paramGrid, 'numeric', 'Value', defaults(k));
                app.(fields{k}).Layout.Row = row;
                app.(fields{k}).Layout.Column = col + 1;
            end

            actionPanel = uipanel(sideGrid, 'Title', '数据接收', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            actionPanel.Layout.Row = 3;
            actionGrid = uigridlayout(actionPanel, [9 1]);
            actionGrid.RowHeight = {34, 34, 30, 34, 34, 34, 34, 34, 34};
            actionGrid.ColumnWidth = {'1x'};
            actionGrid.Padding = [12 10 12 10];
            actionGrid.RowSpacing = 10;
            actionGrid.ColumnSpacing = 8;

            app.SendConfigButton = uibutton(actionGrid, 'push', 'Text', 'Send config', ...
                'ButtonPushedFcn', @(~, e)app.sendConfigButtonPushed(e));
            app.ReceiveHdButton = uibutton(actionGrid, 'push', 'Text', 'Receive H/D', ...
                'ButtonPushedFcn', @(~, e)app.receiveHdButtonPushed(e));
            app.EthStatusField = uieditfield(actionGrid, 'text', ...
                'Editable', 'off', 'Value', 'Ethernet disconnected');
            app.EthConnectButton = uibutton(actionGrid, 'push', 'Text', 'Connect Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.connectEthernetButtonPushed(e));
            app.EthPingButton = uibutton(actionGrid, 'push', 'Text', 'Ping Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.pingEthernetButtonPushed(e));
            app.EthReceiveHdButton = uibutton(actionGrid, 'push', 'Text', 'Receive H/D Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.receiveHdEthernetButtonPushed(e));
            app.EthReceiveClusterButton = uibutton(actionGrid, 'push', 'Text', 'Receive clusters Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.receiveClusterSceneEthernetButtonPushed(e));
            app.EthRunPsConvButton = uibutton(actionGrid, 'push', 'Text', 'Run PS conv Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.runPsConvEthernetButtonPushed(e));
            app.EthRunPlConvButton = uibutton(actionGrid, 'push', 'Text', 'Run PL conv Ethernet', ...
                'ButtonPushedFcn', @(~, e)app.runPlConvEthernetButtonPushed(e));

            convPanel = uipanel(sideGrid, 'Title', '卷积验证', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            convPanel.Layout.Row = 4;
            convGridSmall = uigridlayout(convPanel, [4 1]);
            convGridSmall.RowHeight = {'1x', '1x', '1x', '1x'};
            convGridSmall.ColumnWidth = {'1x'};
            convGridSmall.Padding = [12 10 12 10];
            convGridSmall.RowSpacing = 8;
            convGridSmall.ColumnSpacing = 8;

            app.RunPsConvButton = uibutton(convGridSmall, 'push', 'Text', 'Run PS conv', ...
                'ButtonPushedFcn', @(~, e)app.runPsConvButtonPushed(e));
            app.RunPlConvButton = uibutton(convGridSmall, 'push', 'Text', 'Run PL conv', ...
                'ButtonPushedFcn', @(~, e)app.runPlConvButtonPushed(e));
            app.PlSelfTestButton = uibutton(convGridSmall, 'push', 'Text', 'PL self test', ...
                'ButtonPushedFcn', @(~, e)app.plSelfTestButtonPushed(e));
            app.RunBenchmarkButton = uibutton(convGridSmall, 'push', 'Text', 'Run benchmark', ...
                'ButtonPushedFcn', @(~, e)app.runBenchmarkButtonPushed(e));

            app.SendConfigButton.BackgroundColor = [0.180 0.455 0.650];
            app.ReceiveHdButton.BackgroundColor = [0.180 0.455 0.650];
            app.EthConnectButton.BackgroundColor = [0.115 0.390 0.500];
            app.EthReceiveHdButton.BackgroundColor = [0.115 0.390 0.500];
            app.EthReceiveClusterButton.BackgroundColor = [0.115 0.390 0.500];
            app.EthRunPsConvButton.BackgroundColor = [0.110 0.500 0.360];
            app.EthRunPlConvButton.BackgroundColor = [0.110 0.500 0.360];
            app.RunPsConvButton.BackgroundColor = [0.208 0.545 0.365];
            app.RunPlConvButton.BackgroundColor = [0.208 0.545 0.365];
            app.PlSelfTestButton.BackgroundColor = [0.655 0.410 0.145];
            app.RunBenchmarkButton.BackgroundColor = [0.390 0.365 0.680];

            pagePanel = uipanel(sideGrid, 'Title', '分页', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            pagePanel.Layout.Row = 5;
            pageGrid = uigridlayout(pagePanel, [1 3]);
            pageGrid.ColumnWidth = {'1x', 64, '1x'};
            pageGrid.Padding = [10 8 10 8];
            pageGrid.ColumnSpacing = 8;
            app.PrevPageButton = uibutton(pageGrid, 'push', 'Text', 'Prev', ...
                'ButtonPushedFcn', @(~, e)app.prevPageButtonPushed(e));
            app.PageField = uieditfield(pageGrid, 'text', ...
                'Editable', 'off', 'Value', '1/1', 'HorizontalAlignment', 'center');
            app.NextPageButton = uibutton(pageGrid, 'push', 'Text', 'Next', ...
                'ButtonPushedFcn', @(~, e)app.nextPageButtonPushed(e));

            resultPanel = uipanel(sideGrid, 'Title', '误码统计', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            resultPanel.Layout.Row = 6;
            resultGrid = uigridlayout(resultPanel, [3 2]);
            resultGrid.RowHeight = {'1x', '1x', '1x'};
            resultGrid.ColumnWidth = {64, '1x'};
            resultGrid.Padding = [12 10 12 10];
            resultGrid.RowSpacing = 8;
            resultGrid.ColumnSpacing = 10;
            uilabel(resultGrid, 'Text', 'BER', 'FontWeight', 'bold');
            app.BerField = uieditfield(resultGrid, 'text', 'Editable', 'off', 'Value', 'NaN');
            uilabel(resultGrid, 'Text', 'Bits', 'FontWeight', 'bold');
            app.BitCountField = uieditfield(resultGrid, 'numeric', 'Editable', 'off', 'Value', 0);
            uilabel(resultGrid, 'Text', 'Errors', 'FontWeight', 'bold');
            app.ErrorCountField = uieditfield(resultGrid, 'numeric', 'Editable', 'off', 'Value', 0);

            app.PlMetricArea = uitextarea(sideGrid, 'Editable', 'off');
            app.PlMetricArea.Layout.Row = 7;
            app.PlMetricArea.Value = {'No PL metrics yet'};

            statusPanel = uipanel(sideGrid, 'Title', '状态与接收进度', ...
                'FontWeight', 'bold', 'BackgroundColor', [0.992 0.995 1.000], ...
                'HighlightColor', [0.820 0.865 0.920]);
            statusPanel.Layout.Row = 8;
            statusGrid = uigridlayout(statusPanel, [2 2]);
            statusGrid.RowHeight = {'1x', '1x'};
            statusGrid.ColumnWidth = {62, '1x'};
            statusGrid.Padding = [12 10 12 10];
            statusGrid.RowSpacing = 9;
            statusGrid.ColumnSpacing = 10;
            uilabel(statusGrid, 'Text', 'Status', 'FontWeight', 'bold');
            app.StatusField = uieditfield(statusGrid, 'text', 'Editable', 'off', ...
                'Value', 'Disconnected');
            uilabel(statusGrid, 'Text', 'Mode', 'FontWeight', 'bold');
            app.ModeField = uieditfield(statusGrid, 'text', 'Editable', 'off', 'Value', '');

            app.LogArea = uitextarea(sideGrid, 'Editable', 'off');
            app.LogArea.Layout.Row = 9;
            app.LogArea.Value = {'Log'};
            app.styleSidebarControls();

            app.TabGroup = uitabgroup(root);
            app.TabGroup.SelectionChangedFcn = @(~, ~)app.tabSelectionChanged();
            app.TabGroup.Layout.Row = 2;
            app.TabGroup.Layout.Column = 2;
            app.TimeFreqTab = uitab(app.TabGroup, 'Title', '时域和频域呈现');
            app.ChannelTab = uitab(app.TabGroup, 'Title', '典型信道特性');
            app.ConvTab = uitab(app.TabGroup, 'Title', '卷积输出与采样恢复');
            app.TimeFreqTab.BackgroundColor = [0.940 0.952 0.968];
            app.ConvTab.BackgroundColor = [0.940 0.952 0.968];
            app.BenchmarkTab = uitab(app.TabGroup, 'Title', '加速性能对比');
            app.BenchmarkTab.BackgroundColor = [0.940 0.952 0.968];
            app.AnalogTab = uitab(app.TabGroup, ...
                'Title', 'ADC/DAC Hardware Loop');
            app.AnalogTab.BackgroundColor = [0.940 0.952 0.968];

            app.ClusterTab = uitab(app.TabGroup, 'Title', '簇生灭地图');
            app.ClusterTab.BackgroundColor = [0.940 0.952 0.968];
            app.AcfTab = uitab(app.TabGroup, 'Title', 'ACF 时间自相关');
            app.AcfTab.BackgroundColor = [0.940 0.952 0.968];

            timeGrid = uigridlayout(app.TimeFreqTab, [2 1]);
            timeGrid.RowHeight = {'1x', '1x'};
            timeGrid.Padding = [14 12 14 12];
            timeGrid.RowSpacing = 12;
            timeGrid.BackgroundColor = [0.940 0.952 0.968];
            app.CirAxes = uiaxes(timeGrid);
            app.CirAxes.Layout.Row = 1;
            title(app.CirAxes, 'CIR from received H/D');
            app.FreqCurveAxes = uiaxes(timeGrid);
            app.FreqCurveAxes.Layout.Row = 2;
            title(app.FreqCurveAxes, 'H(f) near carrier');

            app.ChannelTab.BackgroundColor = [0.940 0.952 0.968];
            channelGrid = uigridlayout(app.ChannelTab, [2 2]);
            channelGrid.RowHeight = {'1.35x', '1x'};
            channelGrid.ColumnWidth = {'1x', '1x'};
            channelGrid.Padding = [18 16 18 16];
            channelGrid.RowSpacing = 14;
            channelGrid.ColumnSpacing = 14;
            channelGrid.BackgroundColor = [0.940 0.952 0.968];
            app.PdpAxes = uiaxes(channelGrid);
            app.PdpAxes.Layout.Row = 1;
            app.PdpAxes.Layout.Column = [1 2];
            title(app.PdpAxes, 'Time-Variant PDP');
            app.MetricAxes = uiaxes(channelGrid);
            app.MetricAxes.Layout.Row = 2;
            app.MetricAxes.Layout.Column = 1;
            title(app.MetricAxes, 'RMS Delay Spread CDF');
            app.SiAxes = uiaxes(channelGrid);
            app.SiAxes.Layout.Row = 2;
            app.SiAxes.Layout.Column = 2;
            title(app.SiAxes, 'Stationarity Interval CDF');

            clusterGrid = uigridlayout(app.ClusterTab, [1 2]);
            clusterGrid.ColumnWidth = {'1x', 380};
            clusterGrid.RowHeight = {'1x'};
            clusterGrid.Padding = [18 16 18 16];
            clusterGrid.ColumnSpacing = 14;
            clusterGrid.BackgroundColor = [0.940 0.952 0.968];
            app.ClusterAxes = uiaxes(clusterGrid);
            app.ClusterAxes.Layout.Row = 1;
            app.ClusterAxes.Layout.Column = 1;
            title(app.ClusterAxes, '簇生灭地图');
            app.ClusterStatsTable = uitable(clusterGrid);
            app.ClusterStatsTable.Layout.Row = 1;
            app.ClusterStatsTable.Layout.Column = 2;
            app.ClusterStatsTable.FontName = 'Consolas';
            app.ClusterStatsTable.FontSize = 11;
            app.ClusterStatsTable.ColumnName = {'状态', '说明'};
            app.ClusterStatsTable.ColumnWidth = {72, 240};
            app.ClusterStatsTable.Data = {'状态', '请先接收簇场景数据'};

            acfGrid = uigridlayout(app.AcfTab, [1 1]);
            acfGrid.ColumnWidth = {'1x'};
            acfGrid.RowHeight = {'1x'};
            acfGrid.Padding = [18 16 18 16];
            acfGrid.BackgroundColor = [0.940 0.952 0.968];
            app.AcfAxes = uiaxes(acfGrid);
            app.AcfAxes.Layout.Row = 1;
            app.AcfAxes.Layout.Column = 1;
            title(app.AcfAxes, '2D temporal ACF');

            convGrid = uigridlayout(app.ConvTab, [2 1]);
            convGrid.RowHeight = {'1x', '1x'};
            convGrid.Padding = [14 12 14 12];
            convGrid.RowSpacing = 12;
            convGrid.BackgroundColor = [0.940 0.952 0.968];
            app.WaveAxes = uiaxes(convGrid);
            app.WaveAxes.Layout.Row = 1;
            title(app.WaveAxes, 'Input and convolved output');
            app.LevelAxes = uiaxes(convGrid);
            app.LevelAxes.Layout.Row = 2;
            title(app.LevelAxes, 'Sampling and recovered levels');

            benchGrid = uigridlayout(app.BenchmarkTab, [2 2]);
            benchGrid.RowHeight = {'1x', '1x'};
            benchGrid.ColumnWidth = {'1x', '1x'};
            benchGrid.Padding = [18 16 18 16];
            benchGrid.RowSpacing = 14;
            benchGrid.ColumnSpacing = 14;
            benchGrid.BackgroundColor = [0.940 0.952 0.968];
            app.TrigBenchAxes = uiaxes(benchGrid);
            app.TrigBenchAxes.Layout.Row = 1;
            app.TrigBenchAxes.Layout.Column = 1;
            app.ConvBenchAxes = uiaxes(benchGrid);
            app.ConvBenchAxes.Layout.Row = 1;
            app.ConvBenchAxes.Layout.Column = 2;
            app.SpeedupAxes = uiaxes(benchGrid);
            app.SpeedupAxes.Layout.Row = 2;
            app.SpeedupAxes.Layout.Column = 1;
            app.BenchmarkTable = uitable(benchGrid);
            app.BenchmarkTable.Layout.Row = 2;
            app.BenchmarkTable.Layout.Column = 2;
            app.BenchmarkTable.FontName = 'Consolas';
            app.BenchmarkTable.FontSize = 11;
            app.BenchmarkTable.ColumnName = {'Metric', 'Value'};
            app.BenchmarkTable.Data = {'Status', 'No benchmark data yet'};
            app.renderBenchmarkPage();

            analogGrid = uigridlayout(app.AnalogTab, [3 2]);
            analogGrid.RowHeight = {58, '1x', 92};
            analogGrid.ColumnWidth = {'1x', '1x'};
            analogGrid.Padding = [18 16 18 16];
            analogGrid.RowSpacing = 12;
            analogGrid.ColumnSpacing = 12;
            analogGrid.BackgroundColor = [0.940 0.952 0.968];

            analogControls = uigridlayout(analogGrid, [1 10]);
            analogControls.Layout.Row = 1;
            analogControls.Layout.Column = [1 2];
            analogControls.ColumnWidth = {42, 126, 48, 78, 48, 78, ...
                88, 72, 72, '1x'};
            analogControls.Padding = [4 4 4 4];
            uilabel(analogControls, 'Text', 'Mode', ...
                'FontWeight', 'bold');
            app.AnalogModeDropDown = uidropdown(analogControls, ...
                'Items', {'Analog 4 kS/s', 'Digital 100 MS/s'}, ...
                'Value', 'Analog 4 kS/s');
            uilabel(analogControls, 'Text', 'DAC-A', ...
                'FontWeight', 'bold');
            app.DacAField = uieditfield(analogControls, 'numeric', ...
                'Limits', [0 65535], 'RoundFractionalValues', 'on', ...
                'Value', 32768);
            uilabel(analogControls, 'Text', 'DAC-B', ...
                'FontWeight', 'bold');
            app.DacBField = uieditfield(analogControls, 'numeric', ...
                'Limits', [0 65535], 'RoundFractionalValues', 'on', ...
                'Value', 32768);
            uibutton(analogControls, 'push', 'Text', 'Apply DAC', ...
                'ButtonPushedFcn', @(~, e)app.applyDacCalibration(e));
            uibutton(analogControls, 'push', 'Text', 'Start', ...
                'ButtonPushedFcn', @(~, e)app.startSelectedHardwareMode(e));
            uibutton(analogControls, 'push', 'Text', 'Stop', ...
                'ButtonPushedFcn', @(~, e)app.stopHardwareMode(e));
            uibutton(analogControls, 'push', 'Text', 'Refresh capture', ...
                'ButtonPushedFcn', @(~, e)app.refreshAnalogCapture(e));

            app.Adc0Axes = uiaxes(analogGrid);
            app.Adc0Axes.Layout.Row = 2;
            app.Adc0Axes.Layout.Column = 1;
            title(app.Adc0Axes, 'ADC0 input');
            xlabel(app.Adc0Axes, 'sample');
            ylabel(app.Adc0Axes, '12-bit code');
            app.Adc1Axes = uiaxes(analogGrid);
            app.Adc1Axes.Layout.Row = 2;
            app.Adc1Axes.Layout.Column = 2;
            title(app.Adc1Axes, 'ADC1 measured channel output');
            xlabel(app.Adc1Axes, 'sample');
            ylabel(app.Adc1Axes, '12-bit code');
            app.AnalogStatusArea = uitextarea(analogGrid, ...
                'Editable', 'off', ...
                'Value', {'Connect Ethernet, then start or calibrate.'});
            app.AnalogStatusArea.Layout.Row = 3;
            app.AnalogStatusArea.Layout.Column = [1 2];

            app.UIFigure.Visible = 'on';
        end

        function createComponentsLegacy(app)
            app.OutputDir = app.resolveOutputDir(fileparts(mfilename('fullpath')));
            app.UIFigure = uifigure('Visible', 'off');
            app.UIFigure.Position = [100 100 1220 790];
            app.UIFigure.Name = 'UAV Channel PL Convolution Validation';
            app.UIFigure.Scrollable = 'on';

            titleLabel = uilabel(app.UIFigure);
            titleLabel.Text = 'UAV Channel and PL Convolution Validation';
            titleLabel.FontSize = 23;
            titleLabel.FontWeight = 'bold';
            titleLabel.Position = [24 745 560 30];

            app.TabGroup = uitabgroup(app.UIFigure);
            app.TabGroup.Position = [315 35 875 700];
            app.BenchmarkTab = uitab(app.TabGroup, 'Title', '加速性能对比');
            app.TimeFreqTab = uitab(app.TabGroup, 'Title', '时域和频域呈现');
            app.ChannelTab = uitab(app.TabGroup, 'Title', '典型信道特性');
            app.ConvTab = uitab(app.TabGroup, 'Title', '卷积输出与采样恢复');

            app.CirAxes = uiaxes(app.TimeFreqTab, 'Position', [28 365 815 300]);
            title(app.CirAxes, 'CIR from received H/D');
            app.FreqCurveAxes = uiaxes(app.TimeFreqTab, 'Position', [28 35 815 300]);
            title(app.FreqCurveAxes, 'H(f) near carrier');

            app.PdpAxes = uiaxes(app.ChannelTab, 'Position', [28 365 815 300]);
            title(app.PdpAxes, 'Time-varying multipath taps');
            app.MetricAxes = uiaxes(app.ChannelTab, 'Position', [28 35 815 300]);
            title(app.MetricAxes, 'Typical channel metrics');

            app.AcfAxes = uiaxes(app.AcfTab, 'Position', [28 75 815 560]);
            title(app.AcfAxes, '2D temporal ACF');

            app.WaveAxes = uiaxes(app.ConvTab, 'Position', [28 365 815 300]);
            title(app.WaveAxes, 'Input and convolved output');
            app.LevelAxes = uiaxes(app.ConvTab, 'Position', [28 35 815 300]);
            title(app.LevelAxes, 'Sampling and recovered levels');

            app.TrigBenchAxes = uiaxes(app.BenchmarkTab, 'Position', [30 382 390 265]);
            title(app.TrigBenchAxes, 'Same-batch cycle cost');
            app.ConvBenchAxes = uiaxes(app.BenchmarkTab, 'Position', [455 382 390 265]);
            title(app.ConvBenchAxes, 'Acceleration ratio');
            app.SpeedupAxes = uiaxes(app.BenchmarkTab, 'Position', [30 55 390 265]);
            title(app.SpeedupAxes, 'Numerical error');
            app.BenchmarkTable = uitable(app.BenchmarkTab, 'Position', [455 55 390 265]);
            app.BenchmarkTable.ColumnName = {'Metric', 'Value'};
            app.BenchmarkTable.Data = {'Status', 'No benchmark data yet'};

            uilabel(app.UIFigure, 'Text', 'Port', 'Position', [28 700 55 22]);
            app.PortDropDown = uidropdown(app.UIFigure, 'Position', [95 700 108 22]);
            app.RefreshButton = uibutton(app.UIFigure, 'push', 'Text', 'Refresh', ...
                'Position', [213 700 70 22], 'ButtonPushedFcn', @(~, e)app.refreshPorts());

            uilabel(app.UIFigure, 'Text', 'Baud', 'Position', [28 666 55 22]);
            app.BaudDropDown = uidropdown(app.UIFigure, 'Items', {'9600', '115200'}, ...
                'Value', '115200', 'Position', [95 666 108 22]);
            app.ConnectButton = uibutton(app.UIFigure, 'push', 'Text', 'Connect', ...
                'Position', [213 666 70 22], 'ButtonPushedFcn', @(~, e)app.connectButtonPushed(e));

            labels = {'rp', 'le', 'sr', 'rv', 'tv', 'tp', 'cols', 'Nc0', 'fc', 'sps'};
            defaults = [3, 20, 2, 1, 5, 4, 80, 20, 250000000, 8];
            fields = {'RpField', 'LeField', 'SrField', 'RvField', 'TvField', ...
                'TpField', 'ColsField', 'Nc0Field', 'FcField', 'SpsField'};
            y0 = 625;
            for k = 1:numel(labels)
                row = floor((k - 1) / 2);
                col = mod(k - 1, 2);
                xLabel = 28 + col * 140;
                xField = 75 + col * 140;
                y = y0 - row * 34;
                uilabel(app.UIFigure, 'Text', labels{k}, 'Position', [xLabel y 42 22]);
                app.(fields{k}) = uieditfield(app.UIFigure, 'numeric', ...
                    'Position', [xField y 86 22], 'Value', defaults(k));
            end

            app.SendConfigButton = uibutton(app.UIFigure, 'push', 'Text', 'Send config', ...
                'Position', [28 440 120 27], 'ButtonPushedFcn', @(~, e)app.sendConfigButtonPushed(e));
            app.ReceiveHdButton = uibutton(app.UIFigure, 'push', 'Text', 'Receive H/D', ...
                'Position', [160 440 120 27], 'ButtonPushedFcn', @(~, e)app.receiveHdButtonPushed(e));
            app.RunPsConvButton = uibutton(app.UIFigure, 'push', 'Text', 'Run PS conv', ...
                'Position', [28 405 120 27], 'ButtonPushedFcn', @(~, e)app.runPsConvButtonPushed(e));
            app.RunPlConvButton = uibutton(app.UIFigure, 'push', 'Text', 'Run PL conv', ...
                'Position', [160 405 120 27], 'ButtonPushedFcn', @(~, e)app.runPlConvButtonPushed(e));
            app.PlSelfTestButton = uibutton(app.UIFigure, 'push', 'Text', 'PL self test', ...
                'Position', [28 370 120 27], 'ButtonPushedFcn', @(~, e)app.plSelfTestButtonPushed(e));
            app.RunBenchmarkButton = uibutton(app.UIFigure, 'push', 'Text', 'Run benchmark', ...
                'Position', [160 370 120 27], 'ButtonPushedFcn', @(~, e)app.runBenchmarkButtonPushed(e));

            app.BuildElfButton = uibutton(app.UIFigure, 'push', 'Text', 'Build C + ELF', ...
                'Position', [28 325 120 27], 'ButtonPushedFcn', @(~, e)app.buildElfButtonPushed(e));
            app.BuildHwButton = uibutton(app.UIFigure, 'push', 'Text', 'Build HW + ELF', ...
                'Position', [160 325 120 27], 'ButtonPushedFcn', @(~, e)app.buildHwButtonPushed(e));

            uilabel(app.UIFigure, 'Text', 'Status', 'Position', [28 286 45 22]);
            app.StatusField = uieditfield(app.UIFigure, 'text', ...
                'Position', [78 286 202 22], 'Editable', 'off', 'Value', 'Disconnected');
            uilabel(app.UIFigure, 'Text', 'Mode', 'Position', [28 256 45 22]);
            app.ModeField = uieditfield(app.UIFigure, 'text', ...
                'Position', [78 256 70 22], 'Editable', 'off', 'Value', '');
            uilabel(app.UIFigure, 'Text', 'BER', 'Position', [158 256 32 22]);
            app.BerField = uieditfield(app.UIFigure, 'text', ...
                'Position', [193 256 87 22], 'Editable', 'off', 'Value', 'NaN');
            uilabel(app.UIFigure, 'Text', 'Errors', 'Position', [28 226 45 22]);
            app.ErrorCountField = uieditfield(app.UIFigure, 'numeric', ...
                'Position', [78 226 70 22], 'Editable', 'off', 'Value', 0);
            uilabel(app.UIFigure, 'Text', 'Bits', 'Position', [158 226 32 22]);
            app.BitCountField = uieditfield(app.UIFigure, 'numeric', ...
                'Position', [193 226 87 22], 'Editable', 'off', 'Value', 0);

            app.PrevPageButton = uibutton(app.UIFigure, 'push', 'Text', 'Prev page', ...
                'Position', [28 194 82 24], 'ButtonPushedFcn', @(~, e)app.prevPageButtonPushed(e));
            app.PageField = uieditfield(app.UIFigure, 'text', ...
                'Position', [116 194 64 24], 'Editable', 'off', 'Value', '1/1');
            app.NextPageButton = uibutton(app.UIFigure, 'push', 'Text', 'Next page', ...
                'Position', [186 194 94 24], 'ButtonPushedFcn', @(~, e)app.nextPageButtonPushed(e));

            app.PlMetricArea = uitextarea(app.UIFigure, 'Editable', 'off');
            app.PlMetricArea.Position = [28 95 252 88];
            app.PlMetricArea.Value = {'No PL metrics yet'};

            app.LogArea = uitextarea(app.UIFigure, 'Editable', 'off');
            app.LogArea.Position = [28 20 252 65];
            app.LogArea.Value = {'Log'};
            app.renderBenchmarkPage();

            app.UIFigure.Visible = 'on';
        end
    end

    methods (Static, Access = public)

        function scene = decodeClusterScenePayload(raw)
            raw = uint8(raw(:));
            if numel(raw) < 32
                error("Cluster scene payload too short: %d bytes", numel(raw));
            end

            header = struct();
            header.Magic = readU32(raw, 0);
            header.Version = readU16(raw, 4);
            header.HeaderBytes = readU16(raw, 6);
            header.SnapshotBytes = readU16(raw, 8);
            header.RecordBytes = readU16(raw, 10);
            header.Snapshots = readU16(raw, 12);
            header.Records = readU16(raw, 14);
            header.Flags = readU16(raw, 16);
            header.SnapshotOffset = readU32(raw, 20);
            header.RecordOffset = readU32(raw, 24);
            header.TotalBytes = readU32(raw, 28);

            if header.Magic ~= hex2dec('55534C43')
                error("Cluster scene bad magic 0x%08X", header.Magic);
            end
            if header.HeaderBytes ~= 32 || header.SnapshotBytes ~= 48 || header.RecordBytes ~= 32
                error("Cluster scene unexpected layout: header=%d snapshot=%d record=%d", ...
                    header.HeaderBytes, header.SnapshotBytes, header.RecordBytes);
            end
            if header.TotalBytes > numel(raw)
                error("Cluster scene truncated: header says %d bytes, got %d", ...
                    header.TotalBytes, numel(raw));
            end

            snapN = double(header.Snapshots);
            recN = double(header.Records);
            snapEnd = double(header.SnapshotOffset) + snapN * double(header.SnapshotBytes);
            recEnd = double(header.RecordOffset) + recN * double(header.RecordBytes);
            if snapEnd > header.TotalBytes || recEnd > header.TotalBytes
                error("Cluster scene offsets exceed total payload");
            end

            Snapshot = zeros(snapN, 1);
            NormalCount = zeros(snapN, 1);
            DuctCount = zeros(snapN, 1);
            BornCount = zeros(snapN, 1);
            DeadCount = zeros(snapN, 1);
            RecordStart = zeros(snapN, 1);
            RecordCount = zeros(snapN, 1);
            TxX = zeros(snapN, 1);
            TxY = zeros(snapN, 1);
            TxZ = zeros(snapN, 1);
            RxX = zeros(snapN, 1);
            RxY = zeros(snapN, 1);
            RxZ = zeros(snapN, 1);
            SeaHeight = zeros(snapN, 1);
            TimeSeconds = zeros(snapN, 1);
            for k = 1:snapN
                base = double(header.SnapshotOffset) + (k - 1) * double(header.SnapshotBytes);
                Snapshot(k) = readU16(raw, base + 0);
                NormalCount(k) = readU16(raw, base + 2);
                DuctCount(k) = readU16(raw, base + 4);
                BornCount(k) = readU16(raw, base + 6);
                DeadCount(k) = readU16(raw, base + 8);
                RecordStart(k) = readU16(raw, base + 10);
                RecordCount(k) = readU16(raw, base + 12);
                TxX(k) = readSingle(raw, base + 16);
                TxY(k) = readSingle(raw, base + 20);
                TxZ(k) = readSingle(raw, base + 24);
                RxX(k) = readSingle(raw, base + 28);
                RxY(k) = readSingle(raw, base + 32);
                RxZ(k) = readSingle(raw, base + 36);
                SeaHeight(k) = readSingle(raw, base + 40);
                TimeSeconds(k) = readSingle(raw, base + 44);
            end
            snapshots = table(Snapshot, NormalCount, DuctCount, BornCount, DeadCount, ...
                RecordStart, RecordCount, TxX, TxY, TxZ, RxX, RxY, RxZ, SeaHeight, TimeSeconds);

            Snapshot = zeros(recN, 1);
            ClusterId = zeros(recN, 1);
            Kind = zeros(recN, 1);
            State = zeros(recN, 1);
            PathCol = zeros(recN, 1);
            X = zeros(recN, 1);
            Y = zeros(recN, 1);
            Z = zeros(recN, 1);
            Power = zeros(recN, 1);
            Delay = zeros(recN, 1);
            for k = 1:recN
                base = double(header.RecordOffset) + (k - 1) * double(header.RecordBytes);
                Snapshot(k) = readU16(raw, base + 0);
                ClusterId(k) = readU16(raw, base + 2);
                Kind(k) = readU16(raw, base + 4);
                State(k) = readU16(raw, base + 6);
                PathCol(k) = readU16(raw, base + 8);
                X(k) = readSingle(raw, base + 12);
                Y(k) = readSingle(raw, base + 16);
                Z(k) = readSingle(raw, base + 20);
                Power(k) = readSingle(raw, base + 24);
                Delay(k) = readSingle(raw, base + 28);
            end
            clusters = table(Snapshot, ClusterId, Kind, State, PathCol, X, Y, Z, Power, Delay);

            scene = struct("Header", header, "Snapshots", snapshots, "Clusters", clusters);

            function value = readU16(bytes, offset)
                value = double(typecast(bytes(offset + (1:2)), "uint16"));
            end
            function value = readU32(bytes, offset)
                value = double(typecast(bytes(offset + (1:4)), "uint32"));
            end
            function value = readSingle(bytes, offset)
                value = double(typecast(bytes(offset + (1:4)), "single"));
            end
        end

    end

    methods (Access = public)

        function app = ChannelConvolutionEthApp
            createComponents(app);
            registerApp(app, app.UIFigure);
            refreshPorts(app);
            if nargout == 0
                clear app;
            end
        end

        function delete(app)
            if ~isempty(app.SerialObj) && isvalid(app.SerialObj)
                configureCallback(app.SerialObj, "off");
                delete(app.SerialObj);
            end
            if ~isempty(app.UdpObj)
                delete(app.UdpObj);
            end
            delete(app.UIFigure);
        end
    end
end

classdef De1SocChannelClient < handle
    %DE1SOCCHANNELCLIENT Versioned UDP control for the bare-metal simulator.

    properties
        BoardIp (1,1) string = "192.168.10.2"
        LocalIp (1,1) string = "192.168.10.1"
        Port (1,1) double = 5005
        Timeout (1,1) double = 2
    end

    properties (SetAccess = private)
        Udp
        Sequence (1,1) uint16 = uint16(0)
    end

    methods
        function app = De1SocChannelClient(boardIp, localIp, port)
            if nargin >= 1, app.BoardIp = string(boardIp); end
            if nargin >= 2, app.LocalIp = string(localIp); end
            if nargin >= 3, app.Port = double(port); end
        end

        function connect(app)
            app.disconnect();
            try
                app.Udp = udpport("datagram", "IPV4", ...
                    "LocalHost", char(app.LocalIp), ...
                    "LocalPort", app.Port, "Timeout", app.Timeout);
            catch
                app.Udp = udpport("datagram", "IPV4", ...
                    "LocalPort", app.Port, "Timeout", app.Timeout);
            end
            app.Udp.OutputDatagramSize = 1472;
        end

        function disconnect(app)
            if ~isempty(app.Udp)
                delete(app.Udp);
                app.Udp = [];
            end
        end

        function delete(app)
            app.disconnect();
        end

        function ping(app)
            app.ensureConnected();
            flush(app.Udp);
            request = uint8("PING");
            write(app.Udp, request, "uint8", char(app.BoardIp), app.Port);
            response = app.waitDatagram();
            assert(isequal(response(:), request(:)), ...
                "De1SocChannelClient:PingFailed", ...
                "Board did not return the expected PING payload.");
        end

        function status = start(app, mode, samplesPerSnapshot)
            arguments
                app
                mode (1,1) string {mustBeMember(mode,["digital","analog"])}
                samplesPerSnapshot (1,1) double = 512
            end
            payload = [uint8(1), uint8(mode == "analog"), ...
                typecast(uint16(samplesPerSnapshot), "uint8")];
            status = app.control(1, payload);
        end

        function status = stop(app)
            status = app.control(1, [uint8(0), uint8(0), uint8([0 0])]);
        end

        function status = getStatus(app)
            status = app.control(6, uint8([]));
        end

        function info = generateTimeWindow(app, durationSeconds, ...
                intervalSeconds, waitTimeout)
            arguments
                app
                durationSeconds (1,1) double {mustBeInteger,mustBePositive}
                intervalSeconds (1,1) double {mustBePositive}
                waitTimeout (1,1) double {mustBePositive} = 180
            end
            info = app.queueTimeWindow(durationSeconds, intervalSeconds);
            started = tic;
            state = app.getModelState();
            while state ~= "MODEL_DONE"
                if state == "MODEL_ERROR"
                    error("De1SocChannelClient:Model", ...
                        "Board model reported MODEL_ERROR.");
                end
                if toc(started) > waitTimeout
                    error("De1SocChannelClient:ModelTimeout", ...
                        "Model did not finish within %.1f seconds.", ...
                        waitTimeout);
                end
                pause(0.1);
                state = app.getModelState();
            end
            info.preparationSeconds = toc(started);
        end

        function info = queueTimeWindow(app, durationSeconds, intervalSeconds)
            arguments
                app
                durationSeconds (1,1) double {mustBeInteger,mustBePositive}
                intervalSeconds (1,1) double {mustBePositive}
            end
            modelRate = round(1 / intervalSeconds);
            assert(modelRate >= 1 && ...
                abs(intervalSeconds - 1 / modelRate) < 1e-12, ...
                "De1SocChannelClient:Interval", ...
                "Interval must be the reciprocal of an integer rate.");
            frameCount = durationSeconds * modelRate;
            assert(frameCount + 1 <= 41, ...
                "De1SocChannelClient:Window", ...
                "The current hardware bank supports at most 41 frames.");
            config = int32([3, durationSeconds, modelRate, 1, 5, 4, ...
                80, 20, 250000000]);
            app.control(13, typecast(config, "uint8"));
            info = struct("durationSeconds", durationSeconds, ...
                "intervalSeconds", intervalSeconds, ...
                "frameCount", frameCount, "modelRate", modelRate);
        end

        function state = getModelState(app)
            state = string(app.requestText("GET_MODEL_STATUS"));
        end

        function info = generateModel(app, config, waitTimeout)
            arguments
                app
                config (1,9) double {mustBeInteger}
                waitTimeout (1,1) double {mustBePositive} = 240
            end
            assert(config(1) >= 0 && config(1) <= 4 && ...
                config(6) >= 0 && config(6) <= 4, ...
                "Trajectory type must be in the range 0 through 4.");
            assert(config(2) >= 1 && config(3) >= 1 && ...
                config(2) * config(3) + 1 <= 41, ...
                "Duration and model rate exceed the 41-row H/D bank.");
            assert(config(4) >= 0 && config(4) <= 100 && ...
                config(5) >= 0 && config(5) <= 100, ...
                "Rx/Tx speed must be in the range 0 through 100 m/s.");
            assert(config(7) == 80 && config(8) == 20, ...
                ["The original Vitis model requires 80 paths and exactly " ...
                 "20 initial clusters."]);
            assert(config(9) >= 1e6 && config(9) <= 2e9, ...
                "Carrier frequency must be in the range 1 MHz through 2 GHz.");
            app.control(13, typecast(int32(config), "uint8"));
            started = tic;
            state = app.getModelState();
            while state ~= "MODEL_DONE"
                if state == "MODEL_ERROR" || toc(started) > waitTimeout
                    error("De1SocChannelClient:Model", ...
                        "Model failed or exceeded %.1f seconds: %s", ...
                        waitTimeout, state);
                end
                pause(0.1);
                state = app.getModelState();
            end
            info = struct("config", config, ...
                "frameCount", config(2) * config(3), ...
                "preparationSeconds", toc(started));
        end

        function frame = getHdFrame(app, snapshot)
            validateattributes(snapshot, "numeric", ...
                {"scalar","integer",">=",0,"<=",40});
            raw = app.requestBulk("GET_HD_FRAME " + string(snapshot), ...
                uint16(8));
            assert(numel(raw) >= 32 && ...
                typecast(raw(1:4), "uint32") == uint32(hex2dec("31464448")), ...
                "De1SocChannelClient:HdFrameMagic", ...
                "Invalid real-time H/D frame header.");
            version = typecast(raw(5:6), "uint16");
            headerBytes = double(typecast(raw(7:8), "uint16"));
            sequence = typecast(raw(9:12), "uint32");
            returnedSnapshot = typecast(raw(13:14), "uint16");
            pathCount = double(typecast(raw(15:16), "uint16"));
            simulationTimeUs = typecast(raw(17:20), "uint32");
            modelHash = typecast(raw(21:24), "uint32");
            source = typecast(raw(25:28), "uint32");
            totalFrames = typecast(raw(29:32), "uint32");
            assert(version == 1 && headerBytes == 32 && ...
                returnedSnapshot == snapshot && ...
                numel(raw) == headerBytes + pathCount * 12, ...
                "De1SocChannelClient:HdFrameLayout", ...
                "Invalid real-time H/D frame layout.");
            values = reshape(typecast(raw(headerBytes + 1:end), ...
                "single"), 3, pathCount);
            frame = struct("sequence", sequence, ...
                "snapshot", returnedSnapshot, ...
                "simulationTimeSeconds", double(simulationTimeUs) / 1e6, ...
                "modelHash", modelHash, "source", source, ...
                "totalFrames", totalFrames, ...
                "h", complex(double(values(1, :)), ...
                    double(values(2, :))).', ...
                "delaySeconds", double(values(3, :)).');
        end

        function status = setDac(app, channel, code)
            validateattributes(channel, "numeric", ...
                {"scalar","integer",">=",0,"<=",1});
            validateattributes(code, "numeric", ...
                {"scalar","integer",">=",0,"<=",65535});
            payload = [uint8(channel), typecast(uint16(code), "uint8")];
            status = app.control(11, payload);
        end

        function status = clearAdcCapture(app)
            status = app.control(12, uint8([]));
        end

        function capture = getAdcSamples(app)
            raw = app.requestBulk("GET_ADC_SAMPLES", uint16(7));
            assert(mod(numel(raw), 4) == 0, ...
                "De1SocChannelClient:AdcPayload", ...
                "ADC capture payload is not a whole number of words.");
            words = typecast(uint8(raw), "uint32");
            tagged = uint16(bitand(words, uint32(65535)));
            capture = struct( ...
                "sequence", bitshift(words, -16), ...
                "channel", uint8(bitand(bitshift(tagged, -12), 7)), ...
                "code", uint16(bitand(tagged, uint16(4095))));
        end

        function status = setPage(app, page)
            validateattributes(page, "numeric", ...
                {"scalar","integer",">=",0,"<=",6});
            status = app.control(5, uint8(page));
        end

        function uploadWaveform(app, samples)
            samples = samples(:);
            if isa(samples, "int16")
                samples = bitshift(int32(samples), 5);
            else
                samples = int32(max(-1048576, min(1048575, ...
                    round(double(samples) * 1048576))));
            end
            chunkSamples = 300;
            for offset = 0:chunkSamples:(numel(samples) - 1)
                count = min(chunkSamples, numel(samples) - offset);
                payload = [typecast(uint32(offset), "uint8"), ...
                    typecast(uint16(count), "uint8"), ...
                    typecast(samples(offset + (1:count)), "uint8").'];
                app.control(15, payload);
            end
        end

        function samples = uploadBuiltIn(app, kind, sampleCount)
            arguments
                app
                kind (1,1) string {mustBeMember(kind, ...
                    ["sine","2ask","prbs"])}
                sampleCount (1,1) double ...
                    {mustBeInteger,mustBePositive} = 41 * 512
            end
            assert(sampleCount <= 65536, ...
                "Waveform cannot exceed the 65536-sample DDR buffer.");
            index = (0:sampleCount-1).';
            if kind == "sine"
                samples = 0.45 * sin(2 * pi * index / 32);
            else
                state = uint16(hex2dec("5A3"));
                bits = false(sampleCount, 1);
                for position = 1:sampleCount
                    bits(position) = bitget(state, 11) ~= 0;
                    feedback = bitxor(bitget(state, 11), ...
                        bitget(state, 9));
                    state = bitand(bitshift(state, 1), uint16(2047));
                    state = bitor(state, uint16(feedback));
                end
                if kind == "2ask"
                    symbols = bits(1:ceil(sampleCount / 16));
                    samples = repelem(0.9 * double(symbols) - 0.45, 16);
                    samples = samples(1:sampleCount);
                else
                    samples = 0.9 * double(bits) - 0.45;
                end
            end
            app.uploadWaveform(samples);
        end

        function loadSnapshot(app, h, delaySeconds, snapshot)
            arguments
                app
                h
                delaySeconds
                snapshot (1,1) double ...
                    {mustBeInteger,mustBeNonnegative,mustBeLessThan(snapshot,41)}
            end
            h = h(:);
            delaySeconds = delaySeconds(:);
            assert(numel(h) <= 80 && numel(h) == numel(delaySeconds), ...
                "A snapshot must contain at most 80 matching H/D entries.");
            re = int32(max(-1048576, min(1048575, ...
                round(real(h) * 1048576))));
            im = int32(max(-1048576, min(1048575, ...
                round(imag(h) * 1048576))));
            delay = uint16(max(0, min(1023, ...
                round(double(delaySeconds) * 100e6))));
            for path = 0:79
                if path < numel(h)
                    coeffRe = re(path + 1);
                    coeffIm = im(path + 1);
                    delayValue = delay(path + 1);
                else
                    coeffRe = int32(0);
                    coeffIm = int32(0);
                    delayValue = uint16(0);
                end
                payload = [uint8(snapshot), uint8(path), ...
                    typecast(delayValue, "uint8"), ...
                    typecast(coeffRe, "uint8"), ...
                    typecast(coeffIm, "uint8")];
                app.control(2, payload);
            end
        end

        function status = commitSnapshot(app)
            status = app.control(3, uint8([]));
        end

        function loadInstruction(app, address, instruction)
            validateattributes(address, "numeric", ...
                {"scalar","integer",">=",0,"<=",255});
            payload = [uint8(address), uint8(0), ...
                typecast(uint32(instruction), "uint8")];
            app.control(7, payload);
        end

        function setModelRegister(app, index, value)
            validateattributes(index, "numeric", ...
                {"scalar","integer",">=",0,"<=",15});
            payload = [uint8(index), typecast(uint32(value), "uint8")];
            app.control(8, payload);
        end

        function status = runModel(app, startPc, endPc)
            payload = uint8([startPc, endPc]);
            status = app.control(9, payload);
        end

        function status = submitPcComparison(app, hNmseDb, ...
                convolutionNmseDb, delayErrorSamples, referenceCrc, ...
                boardCrc, passed)
            payload = [typecast(int32(round(hNmseDb * 1000)), "uint8"), ...
                typecast(int32(round(convolutionNmseDb * 1000)), "uint8"), ...
                typecast(uint32(round(delayErrorSamples * 65536)), "uint8"), ...
                typecast(uint32(referenceCrc), "uint8"), ...
                typecast(uint32(boardCrc), "uint8"), ...
                typecast(uint32(logical(passed)), "uint8")];
            status = app.control(14, payload);
        end

        function loadVector(app, bank, index, value)
            validateattributes(bank, "numeric", ...
                {"scalar","integer",">=",0,"<=",1});
            validateattributes(index, "numeric", ...
                {"scalar","integer",">=",0,"<=",3});
            raw = int32(max(-131072, min(131071, ...
                round(double(value) * 131072))));
            payload = [uint8(bank), uint8(index), ...
                typecast(raw, "uint8")];
            app.control(10, payload);
        end
    end

    methods (Access = private)
        function text = requestText(app, command)
            app.ensureConnected();
            flush(app.Udp);
            write(app.Udp, uint8(command), "uint8", ...
                char(app.BoardIp), app.Port);
            text = string(char(app.waitDatagram()));
        end

        function status = control(app, command, payload)
            app.ensureConnected();
            app.Sequence = app.Sequence + 1;
            payload = uint8(payload(:).');
            header = [uint8("UAVC"), typecast(uint16(1), "uint8"), ...
                typecast(uint16(command), "uint8"), ...
                typecast(app.Sequence, "uint8"), ...
                typecast(uint16(numel(payload)), "uint8"), ...
                typecast(app.crc32(payload), "uint8")];
            flush(app.Udp);
            write(app.Udp, [header, payload], "uint8", ...
                char(app.BoardIp), app.Port);
            response = app.waitDatagram();
            assert(numel(response) >= 16 && ...
                isequal(char(response(1:4).'), "UAVR"), ...
                "De1SocChannelClient:BadResponse", ...
                "Invalid control response.");
            version = typecast(response(5:6), "uint16");
            responseCommand = typecast(response(7:8), "uint16");
            sequence = typecast(response(9:10), "uint16");
            payloadBytes = double(typecast(response(11:12), "uint16"));
            expectedCrc = typecast(response(13:16), "uint32");
            body = response(17:end);
            assert(version == 1 && responseCommand == command && ...
                sequence == app.Sequence && numel(body) == payloadBytes && ...
                app.crc32(body) == expectedCrc, ...
                "De1SocChannelClient:ResponseIntegrity", ...
                "Control response version, sequence, length or CRC mismatch.");
            words = typecast(uint8(body), "uint32");
            status = struct( ...
                "acceleratorStatus", words(1), ...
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
        end

        function bytes = requestBulk(app, command, expectedType)
            app.ensureConnected();
            flush(app.Udp);
            write(app.Udp, uint8(command), "uint8", ...
                char(app.BoardIp), app.Port);
            bytes = uint8([]);
            received = false(1, 0);
            session = uint32(0);
            deadline = tic;
            while isempty(received) || ~all(received)
                if toc(deadline) > max(5, app.Timeout)
                    error("De1SocChannelClient:BulkTimeout", ...
                        "Timed out receiving %s.", command);
                end
                packet = app.waitDatagram();
                if numel(packet) < 32 || ...
                        typecast(packet(1:4), "uint32") ~= ...
                        uint32(hex2dec("43485445"))
                    continue;
                end
                packetType = typecast(packet(7:8), "uint16");
                packetSession = typecast(packet(13:16), "uint32");
                packetIndex = double(typecast(packet(17:18), "uint16"));
                packetCount = double(typecast(packet(19:20), "uint16"));
                offset = double(typecast(packet(21:24), "uint32"));
                count = double(typecast(packet(25:26), "uint16"));
                expectedCrc = typecast(packet(29:32), "uint32");
                if packetType ~= expectedType || ...
                        numel(packet) ~= 32 + count || ...
                        app.crc32(packet(33:end)) ~= expectedCrc
                    continue;
                end
                if isempty(received)
                    session = packetSession;
                    received = false(1, packetCount);
                end
                if packetSession ~= session || ...
                        packetIndex >= numel(received)
                    continue;
                end
                needed = offset + count;
                if numel(bytes) < needed
                    bytes(end + 1:needed) = uint8(0); %#ok<AGROW>
                end
                if count ~= 0
                    bytes(offset + (1:count)) = packet(33:end);
                end
                received(packetIndex + 1) = true;
            end
        end

        function ensureConnected(app)
            if isempty(app.Udp) || ~isvalid(app.Udp)
                app.connect();
            end
        end

        function payload = waitDatagram(app)
            startTime = tic;
            while toc(startTime) < app.Timeout
                if app.datagramsAvailable() == 0
                    pause(0.002);
                    continue;
                end
                datagram = read(app.Udp, 1, "uint8");
                if isobject(datagram) && isprop(datagram, "Data")
                    payload = uint8(datagram(1).Data);
                elseif istable(datagram) && ...
                        any(strcmp(datagram.Properties.VariableNames, "Data"))
                    item = datagram.Data(1);
                    if iscell(item), item = item{1}; end
                    payload = uint8(item);
                else
                    payload = uint8(datagram);
                end
                payload = payload(:).';
                return;
            end
            error("De1SocChannelClient:Timeout", ...
                "No UDP response from %s:%d.", app.BoardIp, app.Port);
        end

        function count = datagramsAvailable(app)
            if isprop(app.Udp, "NumDatagramsAvailable")
                count = sum(double(app.Udp.NumDatagramsAvailable));
            elseif isprop(app.Udp, "NumBytesAvailable")
                count = double(app.Udp.NumBytesAvailable > 0);
            else
                count = 0;
            end
        end
    end

    methods (Static, Access = private)
        function value = crc32(data)
            value = uint32(hex2dec("FFFFFFFF"));
            polynomial = uint32(hex2dec("EDB88320"));
            for byte = uint8(data(:).')
                value = bitxor(value, uint32(byte));
                for bit = 1:8
                    if bitand(value, 1)
                        value = bitxor(bitshift(value, -1), polynomial);
                    else
                        value = bitshift(value, -1);
                    end
                end
            end
            value = bitcmp(value);
        end
    end
end

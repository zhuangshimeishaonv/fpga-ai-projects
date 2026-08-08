function results = evaluate_precision_components(projectRoot)
%EVALUATE_PRECISION_COMPONENTS Isolate input/coefficient/output quantization.
arguments
    projectRoot (1,1) string = "E:\FPGA_Projects\de1soc_uav_channel_simulator"
end
golden = load(fullfile(projectRoot, "verification", "golden", ...
    "channel_hd_golden.mat"));
rng(1937, "twister");
sampleCount = 8192;
inputFloat = 0.45 * (2 * rand(sampleCount, 1) - 1);
formats = [15 15 15; 15 19 19; 19 15 19; 19 19 15; 18 19 19; ...
           19 18 19; 19 19 18; 19 19 19];
nmseDb = zeros(size(formats, 1), 1);
for formatIndex = 1:size(formats, 1)
    inputFrac = formats(formatIndex, 1);
    coeffFrac = formats(formatIndex, 2);
    outputFrac = formats(formatIndex, 3);
    inputScale = int64(2^inputFrac);
    coeffScale = int64(2^coeffFrac);
    outputScale = int64(2^outputFrac);
    inputQ = int64(round(inputFloat * double(inputScale)));
    coeffRe = int64(round(real(golden.HClean) * double(coeffScale)));
    coeffIm = int64(round(imag(golden.HClean) * double(coeffScale)));
    worst = -Inf;
    shift = inputFrac + coeffFrac - outputFrac;
    divisor = int64(2^shift);
    bias = int64(2^(shift - 1));
    for snapshot = 1:size(golden.HClean, 1)
        if ~any(golden.validMask(snapshot, :)), continue; end
        reference = complex(zeros(sampleCount, 1));
        accumulatorReal = zeros(sampleCount, 1, "int64");
        accumulatorImag = zeros(sampleCount, 1, "int64");
        for path = 1:size(golden.HClean, 2)
            delay = double(golden.delayQ(snapshot, path));
            destination = (delay + 1):sampleCount;
            source = 1:(sampleCount - delay);
            reference(destination) = reference(destination) + ...
                inputFloat(source) * golden.HClean(snapshot, path);
            accumulatorReal(destination) = accumulatorReal(destination) + ...
                inputQ(source) * coeffRe(snapshot, path);
            accumulatorImag(destination) = accumulatorImag(destination) + ...
                inputQ(source) * coeffIm(snapshot, path);
        end
        outputReal = idivide(accumulatorReal + ...
            int64(accumulatorReal >= 0) .* bias + ...
            int64(accumulatorReal < 0) .* (bias - 1), divisor, "floor");
        outputImag = idivide(accumulatorImag + ...
            int64(accumulatorImag >= 0) .* bias + ...
            int64(accumulatorImag < 0) .* (bias - 1), divisor, "floor");
        outputReal = max(-outputScale, min(outputScale - 1, outputReal));
        outputImag = max(-outputScale, min(outputScale - 1, outputImag));
        fixed = complex(double(outputReal), double(outputImag)) / ...
            double(outputScale);
        current = 10 * log10(sum(abs(fixed - reference).^2) / ...
            sum(abs(reference).^2));
        worst = max(worst, current);
    end
    nmseDb(formatIndex) = worst;
    fprintf("input Q1.%d coeff Q1.%d output Q1.%d -> %.3f dB\n", ...
        inputFrac, coeffFrac, outputFrac, worst);
end
results = array2table([formats nmseDb], "VariableNames", ...
    ["InputFractionBits", "CoefficientFractionBits", ...
     "OutputFractionBits", "ConvolutionNmseDb"]);
end

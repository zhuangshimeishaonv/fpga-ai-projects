function results = sweep_numeric_widths(projectRoot)
%SWEEP_NUMERIC_WIDTHS Find the minimum common fixed-point width for -100 dB.
arguments
    projectRoot (1,1) string = "E:\FPGA_Projects\de1soc_uav_channel_simulator"
end
golden = load(fullfile(projectRoot, "verification", "golden", ...
    "channel_hd_golden.mat"));
rng(1937, "twister");
sampleCount = 8192;
inputFloat = 0.45 * (2 * rand(sampleCount, 1) - 1);
fractionBits = (15:24).';
hNmseDb = zeros(size(fractionBits));
convolutionNmseDb = zeros(size(fractionBits));

for widthIndex = 1:numel(fractionBits)
    frac = fractionBits(widthIndex);
    scale = 2^frac;
    limit = int64(scale - 1);
    inputQ = int64(round(inputFloat * scale));
    coeffRe = int64(max(-scale, min(scale - 1, ...
        round(real(golden.HClean) * scale))));
    coeffIm = int64(max(-scale, min(scale - 1, ...
        round(imag(golden.HClean) * scale))));
    quantizedH = double(coeffRe) / scale + ...
        1i * double(coeffIm) / scale;
    valid = golden.validMask;
    hNmseDb(widthIndex) = 10 * log10(sum(abs(quantizedH(valid) - ...
        golden.HClean(valid)).^2) / sum(abs(golden.HClean(valid)).^2));

    worst = -Inf;
    for snapshot = 1:size(golden.HClean, 1)
        if ~any(valid(snapshot, :)), continue; end
        reference = complex(zeros(sampleCount, 1));
        accumulatorReal = zeros(sampleCount, 1, "int64");
        accumulatorImag = zeros(sampleCount, 1, "int64");
        for path = 1:size(golden.HClean, 2)
            delay = double(golden.delayQ(snapshot, path));
            if delay >= sampleCount, continue; end
            destination = (delay + 1):sampleCount;
            source = 1:(sampleCount - delay);
            reference(destination) = reference(destination) + ...
                inputFloat(source) * golden.HClean(snapshot, path);
            accumulatorReal(destination) = accumulatorReal(destination) + ...
                inputQ(source) * coeffRe(snapshot, path);
            accumulatorImag(destination) = accumulatorImag(destination) + ...
                inputQ(source) * coeffIm(snapshot, path);
        end
        bias = int64(2^(frac - 1));
        outputReal = idivide(accumulatorReal + ...
            int64(accumulatorReal >= 0) .* bias + ...
            int64(accumulatorReal < 0) .* (bias - 1), int64(scale), "floor");
        outputImag = idivide(accumulatorImag + ...
            int64(accumulatorImag >= 0) .* bias + ...
            int64(accumulatorImag < 0) .* (bias - 1), int64(scale), "floor");
        outputReal = max(-int64(scale), min(limit, outputReal));
        outputImag = max(-int64(scale), min(limit, outputImag));
        fixed = complex(double(outputReal), double(outputImag)) / scale;
        nmse = 10 * log10(sum(abs(fixed - reference).^2) / ...
            sum(abs(reference).^2));
        worst = max(worst, nmse);
    end
    convolutionNmseDb(widthIndex) = worst;
    fprintf("Q1.%d H=%9.3f dB convolution=%9.3f dB\n", ...
        frac, hNmseDb(widthIndex), convolutionNmseDb(widthIndex));
end
results = table(fractionBits, hNmseDb, convolutionNmseDb);
writetable(results, fullfile(projectRoot, "verification", "golden", ...
    "numeric_width_sweep.csv"));
end

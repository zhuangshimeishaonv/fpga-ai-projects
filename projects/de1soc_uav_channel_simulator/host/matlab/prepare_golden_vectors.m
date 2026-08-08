function manifest = prepare_golden_vectors(sourceRoot, projectRoot)
%PREPARE_GOLDEN_VECTORS Export the original model's clean H/D data.
%   The source project is read-only. This function writes only to the new
%   DE1-SoC project and converts HClean/DClean to the hardware formats:
%     coefficient: signed Q1.20 complex (21-bit payload in int32 storage)
%     delay:       integer samples at 100 MHz, rounded to nearest

arguments
    sourceRoot (1,1) string = "E:\UAV_Channel_Simulator_Package"
    projectRoot (1,1) string = "E:\FPGA_Projects\de1soc_uav_channel_simulator"
end

sourceFile = fullfile(sourceRoot, "01_MATLAB_App_And_Code", ...
    "data_last", "channel_hd_last.mat");
if ~isfile(sourceFile)
    error("prepare_golden_vectors:MissingSource", ...
        "Golden channel file does not exist: %s", sourceFile);
end

sourceData = load(sourceFile, "HClean", "DClean", "validCount", "params");
assert(isequal(size(sourceData.HClean), [41, 80]), ...
    "Expected HClean to be 41-by-80.");
assert(isequal(size(sourceData.DClean), [41, 80]), ...
    "Expected DClean to be 41-by-80.");

validMask = abs(sourceData.HClean) > 0;
delaySamples = round(sourceData.DClean * 100e6);
assert(all(delaySamples(validMask) >= 0 & delaySamples(validMask) <= 1023), ...
    "A valid path delay exceeds the 1024-sample hardware history.");

coeffReal = int32(max(-1048576, min(1048575, ...
    round(real(sourceData.HClean) * 1048576))));
coeffImag = int32(max(-1048576, min(1048575, ...
    round(imag(sourceData.HClean) * 1048576))));
delayQ = uint16(delaySamples);

generatedDir = fullfile(projectRoot, "software", "channel_runtime", "generated");
verificationDir = fullfile(projectRoot, "verification", "golden");
if ~isfolder(generatedDir), mkdir(generatedDir); end
if ~isfolder(verificationDir), mkdir(verificationDir); end

headerFile = fullfile(generatedDir, "channel_golden_data.h");
writeHeader(headerFile, sourceData.HClean, sourceData.DClean, ...
    coeffReal, coeffImag, delayQ, sourceData.validCount);

goldenFile = fullfile(verificationDir, "channel_hd_golden.mat");
HClean = sourceData.HClean; %#ok<NASGU>
DClean = sourceData.DClean; %#ok<NASGU>
validCount = sourceData.validCount; %#ok<NASGU>
params = sourceData.params; %#ok<NASGU>
save(goldenFile, "HClean", "DClean", "validCount", "params", ...
    "coeffReal", "coeffImag", "delayQ", "validMask", "-v7");

manifest = struct( ...
    "source", sourceFile, ...
    "header", headerFile, ...
    "golden", goldenFile, ...
    "snapshots", size(HClean, 1), ...
    "paths", size(HClean, 2), ...
    "validTaps", nnz(validMask), ...
    "maximumValidPaths", max(sum(validMask, 2)), ...
    "maximumDelaySamples", max(delaySamples(validMask)));

fprintf("Golden vectors: %d snapshots, %d slots, %d valid taps\n", ...
    manifest.snapshots, manifest.paths, manifest.validTaps);
fprintf("Maximum valid paths/snapshot: %d\n", manifest.maximumValidPaths);
fprintf("Maximum delay: %d samples at 100 MHz\n", manifest.maximumDelaySamples);
fprintf("Generated: %s\n", headerFile);
end

function writeHeader(filename, H, D, coeffReal, coeffImag, delayQ, validCount)
fileId = fopen(filename, "wt");
if fileId < 0
    error("prepare_golden_vectors:OpenFailed", ...
        "Cannot create generated header: %s", filename);
end
cleanup = onCleanup(@()fclose(fileId));

fprintf(fileId, "/* Generated from channel_hd_last.mat; do not edit. */\n");
fprintf(fileId, "#ifndef CHANNEL_GOLDEN_DATA_H\n");
fprintf(fileId, "#define CHANNEL_GOLDEN_DATA_H\n\n");
fprintf(fileId, "#include <stdint.h>\n\n");
fprintf(fileId, "#define CHANNEL_GOLDEN_SNAPSHOTS 41u\n");
fprintf(fileId, "#define CHANNEL_GOLDEN_PATHS 80u\n\n");

writeInt32Array(fileId, "channel_coeff_re_q20", coeffReal);
writeInt32Array(fileId, "channel_coeff_im_q20", coeffImag);
writeUint16Array(fileId, "channel_delay_samples", delayQ);
writeUint8Array(fileId, "channel_valid_count", uint8(validCount));
writeFloatArray(fileId, "channel_h_real", single(real(H)));
writeFloatArray(fileId, "channel_h_imag", single(imag(H)));
writeFloatArray(fileId, "channel_delay_seconds", single(D));

fprintf(fileId, "#endif\n");
clear cleanup
end

function writeInt32Array(fileId, name, values)
fprintf(fileId, "static const int32_t %s[%d] = {\n", name, numel(values));
writeIntegerValues(fileId, values, "%d");
fprintf(fileId, "};\n\n");
end

function writeUint16Array(fileId, name, values)
fprintf(fileId, "static const uint16_t %s[%d] = {\n", name, numel(values));
writeIntegerValues(fileId, values, "%u");
fprintf(fileId, "};\n\n");
end

function writeUint8Array(fileId, name, values)
fprintf(fileId, "static const uint8_t %s[%d] = {\n", name, numel(values));
writeIntegerValues(fileId, values, "%u");
fprintf(fileId, "};\n\n");
end

function writeIntegerValues(fileId, values, format)
flat = values.';
flat = flat(:);
for index = 1:numel(flat)
    if mod(index - 1, 12) == 0
        fprintf(fileId, "    ");
    end
    fprintf(fileId, format, flat(index));
    if index ~= numel(flat), fprintf(fileId, ","); end
    if mod(index, 12) == 0 || index == numel(flat)
        fprintf(fileId, "\n");
    else
        fprintf(fileId, " ");
    end
end
end

function writeFloatArray(fileId, name, values)
fprintf(fileId, "static const float %s[%d] = {\n", name, numel(values));
flat = values.';
flat = flat(:);
for index = 1:numel(flat)
    if mod(index - 1, 6) == 0
        fprintf(fileId, "    ");
    end
    if flat(index) == 0
        fprintf(fileId, "0.0f");
    else
        fprintf(fileId, "%.9gf", flat(index));
    end
    if index ~= numel(flat), fprintf(fileId, ","); end
    if mod(index, 6) == 0 || index == numel(flat)
        fprintf(fileId, "\n");
    else
        fprintf(fileId, " ");
    end
end
fprintf(fileId, "};\n\n");
end

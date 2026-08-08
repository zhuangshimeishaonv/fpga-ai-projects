function generate_cluster_scene_header()
%GENERATE_CLUSTER_SCENE_HEADER Export the original deterministic scene.
% The source MAT file is read-only.  The generated payload exactly follows
% the legacy GET_CLUSTER_SCENE binary layout used by ChannelConvolutionEthApp.

projectRoot = fileparts(fileparts(fileparts(mfilename("fullpath"))));
sourceFile = fullfile("E:\UAV_Channel_Simulator_Package", ...
    "01_MATLAB_App_And_Code", "data_last", ...
    "channel_cluster_scene_last.mat");
outputFile = fullfile(projectRoot, "software", "channel_runtime", ...
    "generated", "channel_cluster_scene.h");

assert(isfile(sourceFile), "Missing original cluster scene: %s", sourceFile);
loaded = load(sourceFile, "ClusterScene");
scene = loaded.ClusterScene;
snapshots = scene.Snapshots;
clusters = scene.Clusters;

snapshotCount = height(snapshots);
recordCount = height(clusters);
headerBytes = 32;
snapshotBytes = 48;
recordBytes = 32;
snapshotOffset = headerBytes;
recordOffset = snapshotOffset + snapshotCount * snapshotBytes;
totalBytes = recordOffset + recordCount * recordBytes;
raw = zeros(totalBytes, 1, "uint8");

raw = putU32(raw, 0, hex2dec("55534C43"));
raw = putU16(raw, 4, 1);
raw = putU16(raw, 6, headerBytes);
raw = putU16(raw, 8, snapshotBytes);
raw = putU16(raw, 10, recordBytes);
raw = putU16(raw, 12, snapshotCount);
raw = putU16(raw, 14, recordCount);
raw = putU16(raw, 16, 0);
raw = putU32(raw, 20, snapshotOffset);
raw = putU32(raw, 24, recordOffset);
raw = putU32(raw, 28, totalBytes);

for index = 1:snapshotCount
    base = snapshotOffset + (index - 1) * snapshotBytes;
    raw = putU16(raw, base + 0, snapshots.Snapshot(index));
    raw = putU16(raw, base + 2, snapshots.NormalCount(index));
    raw = putU16(raw, base + 4, snapshots.DuctCount(index));
    raw = putU16(raw, base + 6, snapshots.BornCount(index));
    raw = putU16(raw, base + 8, snapshots.DeadCount(index));
    raw = putU16(raw, base + 10, snapshots.RecordStart(index));
    raw = putU16(raw, base + 12, snapshots.RecordCount(index));
    raw = putF32(raw, base + 16, snapshots.TxX(index));
    raw = putF32(raw, base + 20, snapshots.TxY(index));
    raw = putF32(raw, base + 24, snapshots.TxZ(index));
    raw = putF32(raw, base + 28, snapshots.RxX(index));
    raw = putF32(raw, base + 32, snapshots.RxY(index));
    raw = putF32(raw, base + 36, snapshots.RxZ(index));
    raw = putF32(raw, base + 40, snapshots.SeaHeight(index));
    raw = putF32(raw, base + 44, snapshots.TimeSeconds(index));
end

for index = 1:recordCount
    base = recordOffset + (index - 1) * recordBytes;
    raw = putU16(raw, base + 0, clusters.Snapshot(index));
    raw = putU16(raw, base + 2, clusters.ClusterId(index));
    raw = putU16(raw, base + 4, clusters.Kind(index));
    raw = putU16(raw, base + 6, clusters.State(index));
    raw = putU16(raw, base + 8, clusters.PathCol(index));
    raw = putF32(raw, base + 12, clusters.X(index));
    raw = putF32(raw, base + 16, clusters.Y(index));
    raw = putF32(raw, base + 20, clusters.Z(index));
    raw = putF32(raw, base + 24, clusters.Power(index));
    raw = putF32(raw, base + 28, clusters.Delay(index));
end

fileId = fopen(outputFile, "wt");
assert(fileId >= 0, "Cannot create %s", outputFile);
cleanup = onCleanup(@() fclose(fileId));
fprintf(fileId, "#ifndef CHANNEL_CLUSTER_SCENE_H\n");
fprintf(fileId, "#define CHANNEL_CLUSTER_SCENE_H\n\n");
fprintf(fileId, "#include <stdint.h>\n\n");
fprintf(fileId, "#define CHANNEL_CLUSTER_SCENE_BYTES %uu\n", totalBytes);
fprintf(fileId, "#define CHANNEL_CLUSTER_SNAPSHOTS %uu\n", snapshotCount);
fprintf(fileId, "#define CHANNEL_CLUSTER_RECORDS %uu\n\n", recordCount);
fprintf(fileId, "static const uint8_t channel_cluster_scene_payload[%u] = {\n", totalBytes);
for index = 1:totalBytes
    if mod(index - 1, 16) == 0
        fprintf(fileId, "    ");
    end
    fprintf(fileId, "0x%02x", raw(index));
    if index ~= totalBytes
        fprintf(fileId, ",");
    end
    if mod(index, 16) == 0 || index == totalBytes
        fprintf(fileId, "\n");
    else
        fprintf(fileId, " ");
    end
end
fprintf(fileId, "};\n\n#endif\n");

clear cleanup
decoded = ChannelConvolutionEthApp.decodeClusterScenePayload(raw);
assert(height(decoded.Snapshots) == snapshotCount);
assert(height(decoded.Clusters) == recordCount);
assert(max(abs(decoded.Snapshots.TxX - snapshots.TxX)) < 1e-4);
assert(max(abs(decoded.Clusters.Delay - clusters.Delay)) < 1e-9);
fprintf("Generated %s (%d bytes, %d snapshots, %d records)\n", ...
    outputFile, totalBytes, snapshotCount, recordCount);
end

function raw = putU16(raw, offset, value)
value = uint32(value);
raw(offset + (1:2)) = uint8([bitand(value, 255), ...
    bitand(bitshift(value, -8), 255)]);
end

function raw = putU32(raw, offset, value)
value = uint64(value);
raw(offset + (1:4)) = uint8([bitand(value, 255), ...
    bitand(bitshift(value, -8), 255), ...
    bitand(bitshift(value, -16), 255), ...
    bitand(bitshift(value, -24), 255)]);
end

function raw = putF32(raw, offset, value)
bytes = typecast(single(value), "uint8");
[~, ~, endianFlag] = computer;
if endianFlag == "B"
    bytes = fliplr(bytes);
end
raw(offset + (1:4)) = bytes;
end

const fs = require("fs");

if (process.argv.length !== 7) {
  console.error(
    "usage: node replace_fat32_file.js <image> <partition-lba> <sector-size> <fat-path> <source>"
  );
  process.exit(2);
}

const [, , imagePath, partitionLbaText, sectorSizeText, wantedPath, sourcePath] =
  process.argv;
const partitionLba = Number(partitionLbaText);
const sectorSize = Number(sectorSizeText);
const partitionOffset = partitionLba * sectorSize;
const image = fs.openSync(imagePath, "r+");

function readAt(length, position) {
  const buffer = Buffer.alloc(length);
  const count = fs.readSync(image, buffer, 0, length, position);
  if (count !== length) throw new Error(`short read at ${position}`);
  return buffer;
}

function writeAt(buffer, position) {
  const count = fs.writeSync(image, buffer, 0, buffer.length, position);
  if (count !== buffer.length) throw new Error(`short write at ${position}`);
}

const bpb = readAt(512, partitionOffset);
const bytesPerSector = bpb.readUInt16LE(11);
const sectorsPerCluster = bpb.readUInt8(13);
const reservedSectors = bpb.readUInt16LE(14);
const fatCount = bpb.readUInt8(16);
const totalSectors =
  bpb.readUInt16LE(19) || bpb.readUInt32LE(32);
const sectorsPerFat = bpb.readUInt32LE(36);
const rootCluster = bpb.readUInt32LE(44);

if (bytesPerSector !== sectorSize || !sectorsPerCluster || !sectorsPerFat) {
  throw new Error("unsupported or invalid FAT32 BPB");
}

const fatOffset = partitionOffset + reservedSectors * bytesPerSector;
const dataOffset =
  partitionOffset +
  (reservedSectors + fatCount * sectorsPerFat) * bytesPerSector;
const clusterSize = sectorsPerCluster * bytesPerSector;
const dataSectors =
  totalSectors - reservedSectors - fatCount * sectorsPerFat;
const clusterCount = Math.floor(dataSectors / sectorsPerCluster);

function fatEntry(cluster) {
  return readAt(4, fatOffset + cluster * 4).readUInt32LE(0) & 0x0fffffff;
}

function setFatEntry(cluster, value) {
  const encoded = Buffer.alloc(4);
  encoded.writeUInt32LE(value & 0x0fffffff);
  for (let copy = 0; copy < fatCount; copy += 1) {
    writeAt(
      encoded,
      fatOffset + copy * sectorsPerFat * bytesPerSector + cluster * 4
    );
  }
}

function clusterOffset(cluster) {
  return dataOffset + (cluster - 2) * clusterSize;
}

function clusterChain(first) {
  const result = [];
  const seen = new Set();
  let cluster = first;
  while (cluster >= 2 && cluster < 0x0ffffff8) {
    if (seen.has(cluster)) throw new Error("FAT loop detected");
    seen.add(cluster);
    result.push(cluster);
    cluster = fatEntry(cluster);
  }
  return result;
}

function lfnFragment(entry) {
  const positions = [
    ...Array.from({ length: 5 }, (_, i) => 1 + i * 2),
    ...Array.from({ length: 6 }, (_, i) => 14 + i * 2),
    ...Array.from({ length: 2 }, (_, i) => 28 + i * 2),
  ];
  let text = "";
  for (const position of positions) {
    const code = entry.readUInt16LE(position);
    if (code === 0 || code === 0xffff) break;
    text += String.fromCharCode(code);
  }
  return text;
}

function shortName(entry) {
  const base = entry.subarray(0, 8).toString("ascii").trimEnd();
  const ext = entry.subarray(8, 11).toString("ascii").trimEnd();
  return ext ? `${base}.${ext}` : base;
}

function findRootEntry(name) {
  const fragments = [];
  for (const cluster of clusterChain(rootCluster)) {
    const directory = readAt(clusterSize, clusterOffset(cluster));
    for (let offset = 0; offset < directory.length; offset += 32) {
      const entry = directory.subarray(offset, offset + 32);
      if (entry[0] === 0x00) return null;
      if (entry[0] === 0xe5) {
        fragments.length = 0;
        continue;
      }
      if (entry[11] === 0x0f) {
        fragments[(entry[0] & 0x1f) - 1] = lfnFragment(entry);
        continue;
      }
      const longName = fragments.length ? fragments.join("") : shortName(entry);
      fragments.length = 0;
      if (longName.toLowerCase() === name.toLowerCase()) {
        return {
          position: clusterOffset(cluster) + offset,
          entry: Buffer.from(entry),
          name: longName,
        };
      }
    }
  }
  return null;
}

function createRootEntry(name) {
  const parts = name.split(".");
  if (
    parts.length > 2 ||
    parts[0].length < 1 ||
    parts[0].length > 8 ||
    (parts[1] || "").length > 3
  ) {
    throw new Error(`cannot create non-8.3 root entry ${name}`);
  }

  for (const cluster of clusterChain(rootCluster)) {
    const directory = readAt(clusterSize, clusterOffset(cluster));
    for (let offset = 0; offset < directory.length; offset += 32) {
      if (directory[offset] !== 0x00 && directory[offset] !== 0xe5) continue;
      const entry = Buffer.alloc(32, 0);
      entry.fill(0x20, 0, 11);
      entry.write(parts[0].toUpperCase(), 0, "ascii");
      if (parts[1]) entry.write(parts[1].toUpperCase(), 8, "ascii");
      entry[11] = 0x20;
      return {
        position: clusterOffset(cluster) + offset,
        entry,
        name: name.toUpperCase(),
      };
    }
  }
  throw new Error("no free FAT32 root directory entry");
}

let target = findRootEntry(wantedPath);
if (!target) target = createRootEntry(wantedPath);

let firstCluster =
  (target.entry.readUInt16LE(20) << 16) | target.entry.readUInt16LE(26);
const chain = clusterChain(firstCluster);
const source = fs.readFileSync(sourcePath);
const requiredClusters = Math.ceil(source.length / clusterSize);

if (requiredClusters > chain.length) {
  for (
    let candidate = 2;
    candidate < clusterCount + 2 && chain.length < requiredClusters;
    candidate += 1
  ) {
    if (fatEntry(candidate) === 0) chain.push(candidate);
  }
  if (chain.length < requiredClusters) throw new Error("not enough free FAT clusters");
  for (let index = 0; index < chain.length; index += 1) {
    setFatEntry(
      chain[index],
      index + 1 < chain.length ? chain[index + 1] : 0x0fffffff
    );
  }
}

if (firstCluster < 2) {
  firstCluster = chain[0];
  target.entry.writeUInt16LE((firstCluster >>> 16) & 0xffff, 20);
  target.entry.writeUInt16LE(firstCluster & 0xffff, 26);
}

for (let index = 0; index < requiredClusters; index += 1) {
  const chunk = Buffer.alloc(clusterSize);
  source.copy(
    chunk,
    0,
    index * clusterSize,
    Math.min(source.length, (index + 1) * clusterSize)
  );
  writeAt(chunk, clusterOffset(chain[index]));
}

target.entry.writeUInt32LE(source.length, 28);
writeAt(target.entry, target.position);
fs.fsyncSync(image);
fs.closeSync(image);

console.log(
  `FAT32_REPLACE_OK name=${target.name} bytes=${source.length} clusters=${requiredClusters}`
);

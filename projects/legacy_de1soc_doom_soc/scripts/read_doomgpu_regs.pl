#!/usr/bin/perl
my $base = hex('ff230000');
my $bytes = 0x100;
open($mem, '<', '/dev/mem') or die "open /dev/mem: $!\n";
sysseek($mem, $base, 0) == $base or die "seek /dev/mem: $!\n";
my $data = '';
sysread($mem, $data, $bytes) == $bytes or die "read /dev/mem: $!\n";
my @word = unpack('V*', $data);

for $entry (
    ['ID', 0x000], ['VERSION', 0x004], ['FEATURES', 0x008],
    ['STATUS', 0x00c], ['ERROR', 0x01c], ['BUILD_ID', 0x05c]) {
    ($name, $offset) = @$entry;
    printf "%s=0x%08x\n", $name, $word[$offset / 4];
}

#!/usr/bin/perl
use strict;
use warnings;

@ARGV == 1 or die "Usage: verify-release-zip.pl ARCHIVE\n";
open my $file, '<:raw', $ARGV[0] or die "Cannot open release ZIP.\n";
my $data = do { local $/; <$file> };
close $file or die "Cannot close release ZIP.\n";

sub field {
    my ($offset, $length, $format) = @_;
    $offset >= 0 && $offset + $length <= length($data)
        or die "Truncated release ZIP.\n";
    return unpack($format, substr($data, $offset, $length));
}

# The generated archive is small and uses ordinary ZIP, with no ZIP64, split
# volumes, or comments. Check local headers too, not just central metadata.
my $end = length($data) - 22;
field($end, 4, 'V') == 0x06054b50 or die "ZIP has a comment or invalid end record.\n";
my ($disk, $central_disk, $disk_count, $count, $size, $start, $comment) =
    field($end + 4, 18, 'vvvvVVv');
$disk == 0 && $central_disk == 0 && $disk_count == $count &&
    $count > 0 && $count < 65535 && $comment == 0 && $start + $size == $end
    or die "Unsupported release ZIP layout.\n";

my $position = $start;
for (1 .. $count) {
    field($position, 4, 'V') == 0x02014b50 or die "Invalid ZIP directory entry.\n";
    my ($name_length, $extra_length, $comment_length) = field($position + 28, 6, 'vvv');
    $extra_length == 0 && $comment_length == 0 or die "ZIP directory contains metadata.\n";
    my ($time, $date) = field($position + 12, 4, 'vv');
    $time == 0 && $date == 33 or die "ZIP contains a local build timestamp.\n";
    my $local = field($position + 42, 4, 'V');
    $local < $start && field($local, 4, 'V') == 0x04034b50
        or die "Invalid local ZIP header.\n";
    my ($local_name_length, $local_extra_length) = field($local + 26, 4, 'vv');
    $local_extra_length == 0 or die "Local ZIP header contains metadata.\n";
    my ($local_time, $local_date) = field($local + 10, 4, 'vv');
    $local_time == 0 && $local_date == 33 or die "Local ZIP header contains a build timestamp.\n";
    $local_name_length == $name_length &&
        substr($data, $local + 30, $local_name_length) eq substr($data, $position + 46, $name_length)
        or die "ZIP filenames disagree.\n";
    $position += 46 + $name_length;
}
$position == $end or die "Unexpected ZIP directory data.\n";
print "ZIP metadata: local and central headers are clean.\n";

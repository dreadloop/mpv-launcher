#!/usr/bin/perl
use strict;
use warnings;

@ARGV == 1 or die "Usage: check-build-sources.pl SOURCE_DIRECTORY\n";
my $root = $ARGV[0];
sub read_file {
    my ($name) = @_;
    open my $file, '<', "$root/$name" or die "Cannot read $name.\n";
    local $/;
    return <$file>;
}
my $package = read_file('Package.swift');
my $build = read_file('build.sh');
# These lists intentionally remain independent. Check their explicit current
# syntax, and fail rather than silently ignoring an unfamiliar representation.
my ($sources) = $package =~ /sources:\s*\[([^\]]+)\]/s;
defined $sources or die "Cannot find the production Package.swift source list.\n";
my @package = sort($sources =~ /"([^"\n]+\.swift)"/g);
my @build = sort($build =~ /^\s+([\w.-]+\.swift)\s+\\$/mg);
opendir my $directory, $root or die "Cannot read the source directory.\n";
my @disk = sort grep { /\.swift$/ && -f "$root/$_" } readdir($directory);
closedir $directory;
# Package.swift is a manifest, not a production source.
@disk = grep { $_ ne 'Package.swift' } @disk;
@package && @build && join("\n", @package) eq join("\n", @build) &&
    join("\n", @package) eq join("\n", @disk)
    or die "Production source lists disagree. Update Package.swift and build.sh together.\n";
print "Production source lists match.\n";

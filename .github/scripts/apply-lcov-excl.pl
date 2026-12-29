#!/usr/bin/env perl
# Apply LCOV_EXCL markers that msys geninfo could not honour.
#
# On MSYS2 the base lcov runs under Unix Perl, which cannot open the "D:\\"
# absolute paths the mingw compiler embeds in the gcov data. geninfo reads line
# counts from gcov's JSON (no source needed) but skips exclusion markers because
# it cannot read the .c sources ("some exclusion markers may be ignored"). The
# intentionally-excluded defensive branches then count as missed and coverage
# drops. This pass re-reads the locally available sources and removes the
# excluded line, branch, and function data, exactly as lcov would.
#
# Usage: apply-lcov-excl.pl <coverage.lcov> [source-root]
#        apply-lcov-excl.pl --self-test
use strict;
use warnings;

sub excluded_lines {
    my ($src) = @_;
    my %ex;
    local $/ = "\n";
    open(my $fh, '<', $src) or return \%ex;
    my $inside = 0;
    my $n      = 0;
    while (my $line = <$fh>) {
        $n++;
        if (index($line, 'LCOV_EXCL_STOP') >= 0) { $inside = 0; $ex{$n} = 1; next; }
        if (index($line, 'LCOV_EXCL_START') >= 0) { $inside = 1; $ex{$n} = 1; next; }
        $ex{$n} = 1 if $inside || index($line, 'LCOV_EXCL_LINE') >= 0;
    }
    close($fh);
    return \%ex;
}

sub process_block {
    my ($block, $root) = @_;
    my ($sf) = $block =~ /^SF:(.*)$/m;
    return $block unless defined $sf;
    my $ex = excluded_lines("$root/$sf");
    return $block unless %$ex;

    my %dropped_fn;
    for my $ln (split /\n/, $block) {
        if ($ln =~ /^FN:(\d+),/ && $ex->{$1}) {
            my ($name) = $ln =~ /,([^,]*)$/;
            $dropped_fn{$name} = 1 if defined $name;
        }
    }

    my ($lf, $lh, $brf, $brh, $fnf, $fnh) = (0, 0, 0, 0, 0, 0);
    my @kept;
    for my $ln (split /\n/, $block) {
        if ($ln =~ /^DA:(\d+),(\d+)/) {
            next if $ex->{$1};
            $lf++;
            $lh++ if $2 > 0;
        } elsif ($ln =~ /^BRDA:(\d+),/) {
            next if $ex->{$1};
            $brf++;
            my ($taken) = $ln =~ /,([^,]*)$/;
            $brh++ if defined $taken && $taken ne '-' && $taken ne '0';
        } elsif ($ln =~ /^FN:(\d+),/) {
            next if $ex->{$1};
            $fnf++;
        } elsif ($ln =~ /^FNDA:(\d+),(.*)$/) {
            next if $dropped_fn{$2};
            $fnh++ if $1 > 0;
        } elsif ($ln =~ /^(?:LF|LH|BRF|BRH|FNF|FNH):/) {
            next;
        }
        push @kept, $ln;
    }

    my @result;
    for my $ln (@kept) {
        push @result, $ln;
        if ($ln =~ /^SF:/) {
            push @result, "FNF:$fnf", "FNH:$fnh", "BRF:$brf", "BRH:$brh", "LF:$lf", "LH:$lh";
        }
    }
    return join("\n", @result);
}

sub process_file {
    my ($path, $root) = @_;
    open(my $in, '<', $path) or die "cannot read $path: $!";
    local $/;
    my $content = <$in>;
    close($in);
    my @out;
    for my $block (split /end_of_record\n/, $content) {
        next unless $block =~ /\S/;
        push @out, process_block($block, $root);
    }
    open(my $out, '>', $path) or die "cannot write $path: $!";
    print {$out} join("end_of_record\n", @out), "end_of_record\n";
    close($out);
}

sub self_test {
    require File::Temp;
    my $dir = File::Temp->newdir;
    open(my $c, '>', "$dir/f.c") or die $!;
    print {$c} "int f(int x) {\n";
    print {$c} "    if (!x) {\n";
    print {$c} "        return -1; // LCOV_EXCL_LINE\n";
    print {$c} "    }\n";
    print {$c} "    return x;\n";
    print {$c} "}\n";
    close($c);
    open(my $l, '>', "$dir/c.lcov") or die $!;
    print {$l} "SF:f.c\nFN:1,f\nFNDA:5,f\nFNF:1\nFNH:1\n";
    print {$l} "DA:2,5\nDA:3,0\nDA:5,5\nLF:3\nLH:2\nend_of_record\n";
    close($l);
    process_file("$dir/c.lcov", "$dir");
    open(my $r, '<', "$dir/c.lcov") or die $!;
    local $/;
    my $result = <$r>;
    close($r);
    die "excluded line not removed:\n$result" if $result =~ /^DA:3,0$/m;
    die "LF not recomputed to 2:\n$result"    unless $result =~ /^LF:2$/m;
    die "LH not recomputed to 2:\n$result"    unless $result =~ /^LH:2$/m;
    print "self-test OK\n";
}

if (@ARGV && $ARGV[0] eq '--self-test') {
    self_test();
} else {
    my ($path, $root) = @ARGV;
    $root = '.' unless defined $root;
    process_file($path, $root);
}

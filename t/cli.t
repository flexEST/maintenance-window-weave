use strict;
use warnings;
use Test::More;
use IPC::Open3;
use Symbol 'gensym';
use JSON::PP;
use FindBin;

my $root="$FindBin::Bin/..";
my $json=JSON::PP->new;
sub cli {
    my ($p)=@_;
    my $err=gensym;
    my $pid=open3(my $in,my $out,$err,$^X,"$root/weave.pl",ref($p) ? '-' : $p);
    print {$in} $json->encode($p) if ref($p);
    close $in;
    my ($stdout,$stderr);
    { local $/; $stdout=<$out>; $stderr=<$err> }
    waitpid($pid,0);
    return ($? >> 8, defined($stdout) && length($stdout) ? $json->decode($stdout) : undef, $stderr // '');
}
sub minute_utc { sprintf "2026-12-13T%02d:%02dZ", 5+int($_[0]/60), $_[0]%60 }
sub interval { [map { minute_utc($_) } @_] }
sub expand {
    my ($o)=@_;
    my @minutes;
    for my $r (@{$o->{start_ranges}}) {
        my @v=map { /T(\d+):(\d+)/; ($1-5)*60+$2 } @{$r}{qw(first last)};
        push @minutes,$v[0]..$v[1];
    }
    \@minutes
}
my ($rc,$r,$errors)=cli("$root/examples/payments-cutover.json");
is($rc,0,'demo feasible');
is($errors,'','no warnings');
is($r->{duration_min},70,'duration includes every phase');
is_deeply(expand($r),[20..25,80..110],'two complete inclusive start ranges');
is_deeply($r->{earliest_timeline}[1],{phase=>'cutover',start=>minute_utc(40),end=>minute_utc(75)},'phase offsets from earliest start');
is($r->{constraint_trace}[-1]{starts_remaining},37,'trace counts exact candidate minutes');

my $base={horizon=>interval(0,30),teams=>{ops=>[interval(20,30),interval(0,10),interval(10,20)]},
          blackouts=>{svc=>[interval(5,10),interval(8,12),interval(12,15)]},
          phases=>[{id=>'release',duration_min=>10,teams=>['ops'],resources=>['svc']}]};
($rc,$r)=cli($base);
is_deeply(expand($r),[15..20],'coverage merges, overlapping and adjacent freezes form one deny interval');
$base->{global_blackouts}=[interval(25,26)];
($rc,$r)=cli($base);
is_deeply(expand($r),[15],'can finish at freeze boundary; a minute later fails');
$base->{phases}[0]{duration_min}=31;
($rc,$r)=cli($base);
is($rc,1,'runbook bigger than horizon fails normally');
is($r->{blocking_constraint},'plan exceeds horizon','duration obstruction explained');
$base->{phases}[0]{duration_min}=30;
$base->{phases}[0]{resources}=[];
$base->{global_blackouts}=[];
($rc,$r)=cli($base);
is_deeply(expand($r),[0],'duration equal to horizon leaves one minute instant');
$base->{teams}{ops}=[interval(0,15),interval(16,30)];
($rc,$r)=cli($base);
is($r->{blocking_constraint},'release: team ops','minute-long coverage gap not bridged');
$base->{phases}[0]{teams}=['missing'];
($rc,$r,$errors)=cli($base);
is($rc,2,'unknown team invalid input');
like($errors,qr/unknown identifier 'missing'/,'invalid team identified');
$base->{horizon}[0]='2026-02-29T05:00Z';
($rc,$r,$errors)=cli($base);
is($rc,2,'invalid leap day rejected');
like($errors,qr/not a valid UTC timestamp/,'date diagnostic');
$base->{horizon}=['2028-02-29T23:58Z','2028-03-01T00:02Z'];
$base->{phases}[0]={id=>'release',duration_min=>3};
($rc,$r)=cli($base);
is_deeply($r->{start_ranges},[{first=>'2028-02-29T23:58Z',last=>'2028-02-29T23:59Z'}],'valid leap-day boundary crosses midnight');

srand 28637;
for my $case (1..40) {
    my $start_of_coverage=int rand 9;
    my $end_of_coverage=20+int rand 11;
    my $block=int rand 26;
    my $global=int rand 26;
    my $ready=int rand 25;
    my $margin=int rand 4;
    my $prep=1+int rand 8;
    my $change=1+int rand 8;
    my @brute;
    for my $start (0..30-$prep-$change) {
        my $a=$start+$prep;
        my $b=$a+$change;
        next if $start < $start_of_coverage || $a > $end_of_coverage;
        next if $a < $ready+$margin;
        next if $a < $block+3 && $b > $block;
        next if $start < $global+2 && $b > $global;
        push @brute,$start;
    }
    ($rc,$r)=cli({horizon=>interval(0,30),teams=>{ops=>[interval($start_of_coverage,$end_of_coverage)]},
                 blackouts=>{svc=>[interval($block,$block+3)]},global_blackouts=>[interval($global,$global+2)],
                 prerequisites=>{backup=>{ready_at=>minute_utc($ready),buffer_min=>$margin}},
                 phases=>[{id=>'prepare',duration_min=>$prep,teams=>['ops']},
                          {id=>'cutover',duration_min=>$change,resources=>['svc'],requires=>['backup']}]});
    is_deeply([$rc,expand($r)],[@brute ? 0 : 1,\@brute],"seeded case $case agrees with minute-by-minute oracle");
}
done_testing;

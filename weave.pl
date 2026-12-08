#!/usr/bin/env perl
use strict;
use warnings;
use JSON::PP;
use Time::Local qw(timegm_modern);

sub bad { die "$_[0]\n" }
sub obj { ref $_[0] eq 'HASH' or bad("$_[1] must be an object"); $_[0] }
sub arr { ref $_[0] eq 'ARRAY' or bad("$_[1] must be an array"); $_[0] }
sub id { defined $_[0] && !ref $_[0] && $_[0] =~ /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}\z/a or bad("$_[1] must be an identifier"); "$_[0]" }
sub mins { defined $_[0] && !ref $_[0] && $_[0] =~ /\A[0-9]{1,7}\z/a && $_[0] <= 525600 && $_[0] >= $_[2] or bad("$_[1] must be an integer from $_[2] to 525600"); 0+$_[0] }
sub stamp {
    my ($s,$key)=@_;
    defined $s && !ref $s && $s =~ /\A([0-9]{4})-([0-9]{2})-([0-9]{2})T([0-9]{2}):([0-9]{2})Z\z/a or bad("$key must use YYYY-MM-DDTHH:MMZ");
    my ($year,$month,$day,$hour,$min)=($1,$2,$3,$4,$5);
    my $t=eval { timegm_modern(0,$min,$hour,$day,$month-1,$year)/60 };
    defined $t && fmt($t) eq $s or bad("$key is not a valid UTC timestamp");
    $t
}
sub fmt {
    my @d=gmtime($_[0]*60);
    sprintf '%04d-%02d-%02dT%02d:%02dZ',$d[5]+1900,$d[4]+1,$d[3],$d[2],$d[1];
}
sub range {
    my ($p,$where)=@_;
    arr($p,$where); @$p == 2 or bad("$where must contain two timestamps");
    my ($s,$e)=map { stamp($_,$where) } @$p;
    $s < $e or bad("$where must have start before end");
    [$s,$e]
}
# Normalize overlapping or adjacent half-open intervals.
sub normalize {
    my @out;
    for my $p (sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @_) {
        if (@out && $p->[0] <= $out[-1][1]) {
            $out[-1][1]=$p->[1] if $p->[1] > $out[-1][1];
        } else { push @out, [@$p] }
    }
    \@out
}
sub intersect {
    my ($a,$b)=@_;
    my ($i,$j,@out)=(0,0);
    while ($i < @$a && $j < @$b) {
        my ($x,$y)=($a->[$i],$b->[$j]);
        my $l=$x->[0] > $y->[0] ? $x->[0] : $y->[0];
        my $r=$x->[1] < $y->[1] ? $x->[1] : $y->[1];
        push @out,[$l,$r] if $l < $r;
        $x->[1] < $y->[1] ? $i++ : $j++;
    }
    \@out
}
sub subtract {
    my ($a,$b)=@_;
    my (@out,$j); $j=0;
    for my $p (@$a) {
        my ($s,$e)=@$p;
        ++$j while $j < @$b && $b->[$j][1] <= $s;
        while ($j < @$b && $b->[$j][0] < $e) {
            my ($l,$r)=@{$b->[$j]};
            push @out,[$s,$l] if $s < $l;
            $s=$r if $s < $r;
            last if $s >= $e;
            ++$j;
        }
        push @out,[$s,$e] if $s < $e;
    }
    \@out
}
sub named_lists {
    my ($map,$key)=@_;
    obj($map,$key);
    +{ map { my $n=id($_,$key); $n => normalize(map { range($_,"$key.$n") } @{arr($map->{$n},"$key.$n")}) } keys %$map }
}
sub named_refs {
    my ($raw,$where,$map)=@_;
    my @out; my %seen;
    for (@{arr($raw,$where)}) {
        my $n=id($_,$where); exists $map->{$n} or bad("$where refers to unknown identifier '$n'");
        !$seen{$n}++ or bad("$where repeats '$n'");
        push @out,$n;
    }
    \@out
}
sub plan {
    my ($in)=@_;
    obj($in,'input');
    my ($start,$end)=@{range($in->{horizon},'horizon')};
    my $teams=named_lists($in->{teams},'teams');
    my $blackouts=named_lists($in->{blackouts},'blackouts');
    my $global=normalize(map { range($_,'global_blackouts') } @{arr($in->{global_blackouts} // [],'global_blackouts')});
    my $raw_deps=obj($in->{prerequisites} // {},'prerequisites');
    my %deps;
    for (keys %$raw_deps) {
        my $n=id($_,'prerequisites');
        my $dep=obj($raw_deps->{$n},"prerequisites.$n");
        $deps{$n}={
            ready=>stamp($dep->{ready_at},"prerequisites.$n.ready_at"),
            buffer=>mins($dep->{buffer_min} // 0,"prerequisites.$n.buffer_min",0)
        }
    }
    my $p=arr($in->{phases},'phases');
    @$p or bad('phases cannot be empty');
    my (@phases,$offset,%seen); $offset=0;
    for my $raw (@$p) {
        my $q=obj($raw,'phase');
        my $n=id($q->{id},'phase.id');
        !$seen{$n}++ or bad("duplicate phase '$n'");
        my $dur=mins($q->{duration_min},"$n.duration_min",1);
        push @phases,{
            id=>$n,duration=>$dur,offset=>$offset,
            teams=>named_refs($q->{teams} // [],"$n.teams",$teams),
            resources=>named_refs($q->{resources} // [],"$n.resources",$blackouts),
            requires=>named_refs($q->{requires} // [],"$n.requires",\%deps)
        };
        $offset += $dur;
    }
    # The planner stores integer minutes as half-open runs of permissible start instants.
    my $starts = $start+$offset <= $end ? [[$start,$end-$offset+1]] : [];
    my @constraints;
    my $blocked = @$starts ? undef : 'plan exceeds horizon';
    my $assess = sub {
        my ($phase,$category,$name,$permitted)=@_;
        $starts=intersect($starts,$permitted);
        my $count=0; $count+=$_->[1]-$_->[0] for @$starts;
        my $label="$phase: $category $name";
        push @constraints,{phase=>$phase,type=>$category,id=>$name,starts_remaining=>$count};
        $blocked //= $label if !$count;
    };
    my $shift = sub {
        my ($intervals,$phase)=@_;
        [map { [$_->[0]-$phase->{offset},$_->[1]-$phase->{offset}-$phase->{duration}+1] }
         grep { $_->[1]-$_->[0] >= $phase->{duration} } @$intervals]
    };
    for my $phase (@phases) {
        my $n=$phase->{id};
        $assess->($n,'blackout','global',$shift->(subtract([[$start,$end]],$global),$phase));
        for my $team (@{$phase->{teams}}) {
            $assess->($n,'team',$team,$shift->($teams->{$team},$phase));
        }
        for my $resource (@{$phase->{resources}}) {
            $assess->($n,'blackout',$resource,$shift->(subtract([[$start,$end]],$blackouts->{$resource}),$phase));
        }
        for my $dep (@{$phase->{requires}}) {
            my $first=$deps{$dep}{ready}+$deps{$dep}{buffer}-$phase->{offset};
            $assess->($n,'prerequisite',$dep,$first <= $end ? [[$first,$end+1]] : []);
        }
    }
    my @ranges=map { {first=>fmt($_->[0]),last=>fmt($_->[1]-1)} } @$starts;
    my @timeline;
    if (@$starts) {
        for my $phase (@phases) {
            my $t=$starts->[0][0]+$phase->{offset};
            push @timeline,{phase=>$phase->{id},start=>fmt($t),end=>fmt($t+$phase->{duration})};
        }
    }
    +{duration_min=>$offset,start_ranges=>\@ranges,earliest_timeline=>\@timeline,
      blocking_constraint=>$blocked,constraint_trace=>\@constraints}
}

if (@ARGV==1 && $ARGV[0] eq '--help') {
    print "Usage: perl weave.pl PLAN.json   (use - to read stdin)\n"; exit 0;
}
if (@ARGV!=1) { print STDERR "Usage: perl weave.pl PLAN.json\n"; exit 2 }
my $result=eval {
    my $raw;
    {
        local $/;
        if ($ARGV[0] eq '-') { binmode STDIN; $raw=<STDIN> }
        else { open my $f,'<:raw',$ARGV[0] or bad("cannot open input: $!"); $raw=<$f> }
    }
    defined $raw or bad('empty input');
    plan(JSON::PP->new->utf8->decode($raw));
};
if ($@) { chomp(my $err=$@); print STDERR "Invalid plan: $err\n"; exit 2 }
print JSON::PP->new->canonical->pretty->utf8->encode($result);
exit(@{$result->{start_ranges}} ? 0 : 1);

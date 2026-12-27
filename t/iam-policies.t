use strict;
use warnings;

use Amazon::Lambda::Runtime::Builder::Helper;
use English qw(-no_match_vars);
use File::Temp qw(tempdir);
use JSON::PP qw(encode_json decode_json);
use Test::More;

########################################################################
package Local::IAM;
########################################################################

# Behaves like AWS: a role with policies cannot be deleted.
sub ListAttachedRolePolicies { return { AttachedPolicies => [ map { { PolicyArn => $_ } } @{ $_[0]->{managed} } ] }; }
sub ListRolePolicies { return { PolicyNames => [ sort keys %{ $_[0]->{inline} } ] }; }

sub PutRolePolicy {
  my ( $self, $request ) = @_;

  $self->{inline}->{ $request->{PolicyName} } = $request->{PolicyDocument};

  return {};
}

sub GetRolePolicy { return { PolicyName => $_[1]->{PolicyName}, PolicyDocument => $_[0]->{inline}->{ $_[1]->{PolicyName} } }; }

sub DetachRolePolicy {
  my ( $self, $request ) = @_;

  $self->{managed} = [ grep { $_ ne $request->{PolicyArn} } @{ $self->{managed} } ];

  return {};
}

sub DeleteRolePolicy {
  my ( $self, $request ) = @_;

  die "AccessDenied\n"
    if $self->{denied};

  delete $self->{inline}->{ $request->{PolicyName} };

  return {};
}

sub DeleteRole {
  my ($self) = @_;

  die "DeleteConflict\n"
    if @{ $self->{managed} } || %{ $self->{inline} };

  return $self->{deleted} = {};
}

########################################################################
package Local::Helper;
########################################################################

use parent -norequire, qw(Amazon::Lambda::Runtime::Builder::Helper);
use English qw(-no_match_vars);

sub get_args { return @{ $_[0]->{args} }; }
sub _iam     { return $_[0]->{iam}; }

sub _handle_response {
  my ( $self, $response ) = @_;

  die $EVAL_ERROR
    if $EVAL_ERROR;

  return $response;
}

########################################################################
package main;
########################################################################

my $dir = tempdir( CLEANUP => 1 );

########################################################################
sub helper {
########################################################################
  my (%iam) = @_;

  return bless { iam => bless( { managed => [], inline => {}, %iam }, 'Local::IAM' ) }, 'Local::Helper';
}

########################################################################
sub put_policies {
########################################################################
  my ($policies) = @_;

  open my $fh, '>', "$dir/policies.json"
    or die $OS_ERROR;

  print {$fh} encode_json($policies);

  close $fh;

  my $helper = helper();
  $helper->{args} = [ 'role-name:example', "policy-document:file://$dir/policies.json" ];
  $helper->cmd_iam_put_role_policies;

  return { map { $_ => decode_json( $helper->{iam}->{inline}->{$_} ) } keys %{ $helper->{iam}->{inline} } };
}

my $document = { Version => '2012-10-17', Statement => [ { Effect => 'Allow', Action => 's3:GetObject', Resource => '*' } ] };

########################################################################
subtest 'policy file' => sub {
########################################################################
  is_deeply( put_policies($document), { 'custom-policies' => $document }, 'policy document' );

  my $named = { PolicyName => 'mine', PolicyDocument => $document };
  is_deeply( put_policies($named), { mine => $document }, 'one named policy' );
  is_deeply( put_policies( [ $named, { %{$named}, PolicyName => 'other' } ] ),
    { mine => $document, other => $document }, 'list of named policies' );

  is_deeply( put_policies( { Version => '2012-10-17', Statement => $document->{Statement}->[0] } )->{'custom-policies'}->{Statement},
    $document->{Statement}->[0], 'a statement does not have to be a list' );

  my %invalid = (
    'neither shape'  => [ { Version => '2012-10-17' }, qr/must\scontain\san\sIAM\spolicy\sdocument/xsm ],
    'no name'        => [ [ { PolicyDocument => $document } ], qr/must\shave\sa\sPolicyName/xsm ],
    'no document'    => [ [ { PolicyName => 'mine' } ], qr/missing\sPolicyDocument/xsm ],
  );

  foreach my $name ( sort keys %invalid ) {
    my ( $policies, $expected ) = @{ $invalid{$name} };

    eval { put_policies($policies); };
    like( $EVAL_ERROR, $expected, $name );
  }

  done_testing;
};

########################################################################
subtest 'teardown' => sub {
########################################################################
  my $policies = sub { return ( managed => [qw(arn:one arn:two)], inline => { a => '{}', b => '{}' } ); };

  my $helper = helper( $policies->() );
  $helper->{args} = ['example'];

  eval { $helper->cmd_iam_delete_role; };
  like( $EVAL_ERROR, qr/DeleteConflict/, 'a role with policies cannot be deleted' );

  $helper->cmd_iam_detach_all_policies;
  is_deeply( $helper->{iam}->{managed}, [], 'managed policies detached' );
  is_deeply( $helper->{iam}->{inline}, {}, 'inline policies deleted' );

  $helper->cmd_iam_delete_role;
  ok( $helper->{iam}->{deleted}, 'now it can' );

  $helper = helper();
  $helper->{args} = ['example'];
  $helper->cmd_iam_detach_all_policies;
  pass('a role without policies is not an error');

  $helper = helper( $policies->(), denied => 1 );
  $helper->{args} = ['example'];
  eval { $helper->cmd_iam_detach_all_policies; };
  like( $EVAL_ERROR, qr/AccessDenied/, 'errors are reported' );

  done_testing;
};

done_testing;

1;

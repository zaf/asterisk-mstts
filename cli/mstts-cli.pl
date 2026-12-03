#!/usr/bin/env perl

#
# Script that uses Azure Speech for speech synthesis.
#
# Copyright (C) 2018, Lefteris Zafiris <zaf@fastmail.com>
#
# This program is free software, distributed under the terms of
# the GNU General Public License Version 2.
#

use warnings;
use strict;
use utf8;
use Encode qw(decode encode);
use Getopt::Long;
use File::Temp qw(tempfile);
use LWP::UserAgent;
use LWP::ConnCache;

# -------------------------------------- #
# Azure Speech resource key            #
my $key = "";
# -------------------------------------- #

my @text;
my @rawlist;
my $input;
my $file;
my $outfile;
my $quiet;
my $lang       = "en-US";
my $gender     = "Female";
my $region     = "westus";
my $format     = "raw-16khz-16bit-mono-pcm";
my $samplerate = 16000;
my $level      = -3;
my $speed      = 1;
my $timeout    = 15;
my $url        = "https://" . $region . ".tts.speech.microsoft.com/cognitiveservices/v1";
my %lang_list  = get_lang_list();
my $sox        = `/usr/bin/which sox`;

fatal("sox is missing. Aborting.") if (!$sox);
chomp($sox);

# Parse CLI options
Getopt::Long::Configure("bundling", "no_ignore_case", "permute", "no_getopt_compat");
GetOptions (
	"k=s" => \$key,
	"t=s" => \$input,
	"f=s" => \$file,
	"l=s" => \$lang,
	"g=s" => \$gender,
	"r=i" => \$samplerate,
	"o=s" => \$outfile,
	"n=f" => \$level,
	"s=f" => \$speed,
	"q"   => \$quiet,
	"v"   => \&print_lang_list,
	"h"   => \&help_message,
) or help_message();

fatal("No API Key provided.") if (!$key);
if ($file) {
	if (open(my $fh, "<", $file)) {
		$input = do { local $/; <$fh> };
		close($fh);
	} else {
		fatal("Cant read file $file");
	}
}
if ($gender =~ /^m(ale)?$/i) {
	$gender = "Male";
} else {
	$gender = "Female";
}
fatal("Unsupported language/gender combination.") if (!exists $lang_list{"$lang-$gender"});

$input = decode('utf8', $input);
for ($input) {
	# Split input into chunks of roughly 1000 chars #
	s/[\\|*~<>^\n\(\)\[\]\{\}[:cntrl:]]/ /g;
	s/\s+/ /g;
	s/^\s|\s$//g;
	@text = /.{1,1000}(?:[.,?!:;]|\s|$)|.{1,1000}/g;
}
fatal("No text passed for synthesis.") if (!length($text[0]));

# Initialize User agent #
my $ua = LWP::UserAgent->new(ssl_opts => {verify_hostname => 1});
$ua->agent("MSTTS CLI");
$ua->env_proxy;
$ua->conn_cache(LWP::ConnCache->new());
$ua->timeout($timeout);

my ($atoken, $atoken_expire) = get_access_token();

foreach my $line (@text) {
	# Get speech data chunks and save them in temp files #
	$line = encode('utf8', $line);
	$line =~ s/^\s+|\s+$//g;
	next if (length($line) == 0);
	(my $ssml_line = $line) =~ s/&/&amp;/g;
	($atoken, $atoken_expire) = get_access_token() if (time > $atoken_expire - 10);

	my $data = "<speak version='1.0' xmlns='http://www.w3.org/2001/10/synthesis' xml:lang='" . $lang . "'><voice xml:lang='". $lang
	. "' xml:gender='" . $gender . "' name='" . $lang_list{"$lang-$gender"}
	. "'>" . $ssml_line ."</voice></speak>";
	my $ua_response = $ua->post(
		$url,
		"Content-type" => "application/ssml+xml",
		"X-Microsoft-OutputFormat" => $format,
		"Authorization" => $atoken,
		"Content" => $data,
	);
	fatal("Failed to fetch file:", $ua_response->status_line) if (!$ua_response->is_success);

	my ($tmpfh, $tmpname) = tempfile(
		"bingtts_XXXXXX",
		SUFFIX => ".raw",
		TMPDIR => 1,
		UNLINK => 1,
	);
	binmode $tmpfh;
	print $tmpfh $ua_response->decoded_content( charset => 'none' );
	close $tmpfh;
	push(@rawlist, ('-r', '16000', '-b', '16', '-c', '1', '-e', 'signed-integer', $tmpname));
}

# Set sox args and process sound files #
my @soxargs = ($sox, '-q', "--norm=$level", @rawlist);
if ($outfile) {
	push(@soxargs, ($outfile));
} else {
	push(@soxargs, ('-t', 'alsa', '-d'));
}
push(@soxargs, ('tempo', '-s', $speed)) if ($speed != 1);
push(@soxargs, ('rate', $samplerate)) if ($samplerate != 16000);

fatal("sox failed to process sound file.") if (system(@soxargs));
exit 0;

sub get_access_token {
	my $response = $ua->post(
		"https://" . $region . ".api.cognitive.microsoft.com/sts/v1.0/issueToken",
		"Ocp-Apim-Subscription-Key" => $key,
	);
	fatal("Failed to get Access Token:", $response->status_line) if (!$response->is_success);
	return ("Bearer " . $response->content, time + 600);
}

sub print_lang_list {
	print "Supported language/gender pairs:\n";
	print "$_\n" for (keys %lang_list);
	exit 1;
}

sub say_msg {
	# Print messages to stderr if 'quiet' flag is not set #
	my $message = join(" ", @_);
	warn "$message\n" if (!$quiet);
	return;
}

sub fatal {
	say_msg(@_);
	exit 1;
}

sub help_message {
	print "\nText to speech synthesis using the Azure Speech API.\n\n",
	"Supported options:\n",
	" -t <text>      text string to synthesize\n",
	" -f <file>      text file to synthesize\n",
	" -l <lang>      specify the language to use, defaults to 'en-US' (US English)\n",
	" -g <gender>    specify the voice gender, defaults to 'f' (female)\n",
	" -r <rate>      specify the output sampling rate in Hertz (default 16000)\n",
	" -o <filename>  save output as file\n",
	" -n <dB-level>  normalize the audio to the given level (default -3)\n",
	" -s <factor>    specify the speech rate speed factor (default 1.0)\n",
	" -k <key>       set the Azure Speech resource key\n",
	" -q             quiet (Don't print any messages or warnings)\n",
	" -h             this help message\n",
	" -v             list supported language/gender pairs\n\n",
	"Examples:\n",
	"$0 -t \"Hello world\"\n\tHave the synthesized speech played back to the user.\n",
	"$0 -o hello.wav -l en-GB -t \"Hello world\"\n\tSave the synthesized speech as a sound file.\n\n";
	exit 1;
}

# https://learn.microsoft.com/en-us/azure/ai-services/speech-service/language-support?tabs=tts
sub get_lang_list {
	my %list = (
		"ar-EG-Female"	=> "ar-EG-SalmaNeural",
		"ar-SA-Male"	=> "ar-SA-HamedNeural",
		"bg-BG-Male"	=> "bg-BG-BorislavNeural",
		"ca-ES-Female"	=> "ca-ES-JoanaNeural",
		"cs-CZ-Male"	=> "cs-CZ-AntoninNeural",
		"da-DK-Female"	=> "da-DK-ChristelNeural",
		"de-AT-Male"	=> "de-AT-JonasNeural",
		"de-CH-Male"	=> "de-CH-JanNeural",
		"de-DE-Female"	=> "de-DE-KatjaNeural",
		"de-DE-Male"	=> "de-DE-ConradNeural",
		"el-GR-Male"	=> "el-GR-NestorasNeural",
		"en-AU-Female"	=> "en-AU-NatashaNeural",
		"en-CA-Female"	=> "en-CA-ClaraNeural",
		"en-GB-Female"	=> "en-GB-SoniaNeural",
		"en-GB-Male"	=> "en-GB-RyanNeural",
		"en-IE-Male"	=> "en-IE-ConnorNeural",
		"en-IN-Female"	=> "en-IN-NeerjaNeural",
		"en-IN-Male"	=> "en-IN-PrabhatNeural",
		"en-US-Female"	=> "en-US-JennyNeural",
		"en-US-Male"	=> "en-US-ChristopherNeural",
		"es-ES-Female"	=> "es-ES-ElviraNeural",
		"es-ES-Male"	=> "es-ES-AlvaroNeural",
		"es-MX-Female"	=> "es-MX-DaliaNeural",
		"es-MX-Male"	=> "es-MX-JorgeNeural",
		"fi-FI-Female"	=> "fi-FI-NooraNeural",
		"fr-CA-Female"	=> "fr-CA-SylvieNeural",
		"fr-CH-Male"	=> "fr-CH-FabriceNeural",
		"fr-FR-Female"	=> "fr-FR-DeniseNeural",
		"fr-FR-Male"	=> "fr-FR-HenriNeural",
		"he-IL-Male"	=> "he-IL-AvriNeural",
		"hi-IN-Female"	=> "hi-IN-SwaraNeural",
		"hi-IN-Male"	=> "hi-IN-MadhurNeural",
		"hr-HR-Male"	=> "hr-HR-SreckoNeural",
		"hu-HU-Male"	=> "hu-HU-TamasNeural",
		"id-ID-Male"	=> "id-ID-ArdiNeural",
		"it-IT-Male"	=> "it-IT-DiegoNeural",
		"ja-JP-Female"	=> "ja-JP-NanamiNeural",
		"ja-JP-Male"	=> "ja-JP-KeitaNeural",
		"ko-KR-Female"	=> "ko-KR-SunHiNeural",
		"ms-MY-Male"	=> "ms-MY-OsmanNeural",
		"nb-NO-Female"	=> "nb-NO-PernilleNeural",
		"nl-NL-Female"	=> "nl-NL-ColetteNeural",
		"pl-PL-Female"	=> "pl-PL-ZofiaNeural",
		"pt-BR-Female"	=> "pt-BR-FranciscaNeural",
		"pt-BR-Male"	=> "pt-BR-AntonioNeural",
		"pt-PT-Female"	=> "pt-PT-RaquelNeural",
		"ro-RO-Male"	=> "ro-RO-EmilNeural",
		"ru-RU-Female"	=> "ru-RU-SvetlanaNeural",
		"ru-RU-Male"	=> "ru-RU-DmitryNeural",
		"sk-SK-Male"	=> "sk-SK-LukasNeural",
		"sl-SI-Male"	=> "sl-SI-RokNeural",
		"sv-SE-Female"	=> "sv-SE-SofieNeural",
		"ta-IN-Male"	=> "ta-IN-ValluvarNeural",
		"th-TH-Male"	=> "th-TH-NiwatNeural",
		"tr-TR-Female"	=> "tr-TR-EmelNeural",
		"vi-VN-Male"	=> "vi-VN-NamMinhNeural",
		"zh-CN-Female"	=> "zh-CN-XiaoxiaoNeural",
		"zh-CN-Male"	=> "zh-CN-YunxiNeural",
		"zh-HK-Female"	=> "zh-HK-HiuMaanNeural",
		"zh-HK-Male"	=> "zh-HK-WanLungNeural",
		"zh-TW-Female"	=> "zh-TW-HsiaoChenNeural",
		"zh-TW-Male"	=> "zh-TW-YunJheNeural",
	);
	return %list;
}


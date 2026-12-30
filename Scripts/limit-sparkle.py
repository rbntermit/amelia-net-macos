"""Apply only to an extracted, hash-verified copy of Sparkle 2.10.1."""
from pathlib import Path
import sys

source = Path(sys.argv[1]) / "Downloader" / "SPUDownloader.m"
suffix = {"proxy": "", "vpn": "-vpn"}[sys.argv[2]]
guard = r'''
    NSString *base = @"https://sub.ameliajustamelia.com:9443/app/macos/";
    NSString *absolute = request.URL.absoluteString;
    BOOL allowed = [absolute isEqualToString:[base stringByAppendingString:@"appcast@SUFFIX@.xml"]];
    if (!allowed && [absolute hasPrefix:base]) {
        NSString *name = [absolute substringFromIndex:base.length];
        NSRange match = [name rangeOfString:@"^Amelia[.]Net-[0-9]+[.][0-9]+[.][0-9]+-macOS-universal@SUFFIX@[.]dmg$"
                                    options:NSRegularExpressionSearch];
        allowed = match.location == 0 && match.length == name.length;
    }
    if (!allowed) {
        [_delegate downloaderDidFailWithError:[NSError errorWithDomain:SUSparkleErrorDomain code:SUDownloadError
            userInfo:@{NSLocalizedDescriptionKey: @"Недопустимый источник обновления Amelia.Net"}]];
        return;
    }
'''.replace("@SUFFIX@", suffix)
redirect = '''
- (void)URLSession:(NSURLSession *)__unused session task:(NSURLSessionTask *)__unused task
        willPerformHTTPRedirection:(NSHTTPURLResponse *)__unused response
        newRequest:(NSURLRequest *)__unused request
        completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler
{
    // Canonical artifact URLs only. Refuse every redirect before the next request.
    completionHandler(nil);
}
'''
text = source.read_text(encoding="utf-8")
start = "    _downloadSession = [NSURLSession"
method = "- (void)startDownloadWithRequest:"
if text.count(start) != 1 or text.count(method) != 1 or "willPerformHTTPRedirection" in text:
    raise SystemExit("Unexpected Sparkle downloader")
source.write_text(text.replace(start, guard + start).replace(method, redirect + "\n" + method), encoding="utf-8")

src = File.read("test/webclient/real.rb").split(/^# An app on adb/)[0].sub("__dir__", "File.expand_path('test/webclient')"); OUT = File.expand_path("results"); require "fileutils"; FileUtils.mkdir_p(OUT); eval(src)
d = Driver.new(%w[safaridriver --port 9555], 9555, { "browserName" => "safari" })
begin
  { "plain" => "data:text/html,<body style='background:white'><h1 style='color:black;font:60px Helvetica'>A plain sentence.</h1><div style='width:300px;height:100px;background:red'></div>", "blank-svg" => "data:text/html,<svg width=400 height=300><circle cx=100 cy=100 r=80 fill=blue /><text x=20 y=250 font-size=50>Text</text></svg>" }.each { |n, u| d.open(u); sleep 2; d.shot(n) }
  puts d.about.slice("browserVersion", "safari:platformVersion"), d.js("return document.body.textContent;")
ensure d.quit
end

# frozen_string_literal: true

require_relative "support"
require "open3"

# Half a minute of bench/workload.rb (1.1.9): a real server with every pack,
# players over real connections who log in, fight, swim, use the demonstration
# of triggers, quit, lose their connection and come back, while staff spawn,
# destroy and reload packs, whole and in part, with a hot reboot in the middle.
# Nobody may be cut off, nothing logged as an error, no handler or timer left
# without an owner.
class TestWorkload < Minitest::Test
  def test_players_come_and_go_while_packs_are_reloaded
    Dir.mktmpdir do |dir|
      file = File.join(dir, "out.json")
      text, st = Open3.capture2e(RbConfig.ruby, File.join(YamiMUD::ROOT, "bench", "workload.rb"), "--players", "6", "--minutes", "0.5", "--staff-every", "3.5", "--hotboot", "--out", file,
                                 *(ENV["YAMIMUD_TEST_SELECTOR"] ? ["--selector", ENV["YAMIMUD_TEST_SELECTOR"]] : []))
      assert st.success?, text[-3000..] || text
      r = JSON.parse(File.read(file))
      assert_empty r["problems"]
      assert_operator r["counts"]["logins"], :>=, 6
      assert_operator r["counts"]["reloads"], :>=, 4
      assert_equal 1, r["counts"]["hotboots"]
      assert_operator r["counts"]["commands"], :>, 50
    end
  end
end

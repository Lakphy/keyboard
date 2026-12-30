// Local, stateless converter for the v10 paired benchmark. Only Latin keys
// arrive on stdin. Candidate slots with unconverted keys remain empty.
#include <rime_api.h>

#include <iostream>
#include <string>

struct Cleanup {
  RimeApi* api;
  RimeSessionId session;
  ~Cleanup() {
    if (session) api->destroy_session(session);
    api->finalize();
  }
};

int main(int argc, char** argv) {
  if (argc != 3) return 2;
  RimeApi* api = rime_get_api();
  RIME_STRUCT(RimeTraits, traits);
  traits.app_name = "rime.keyboard_benchmark";
  traits.shared_data_dir = argv[1];
  traits.user_data_dir = argv[2];
  traits.log_dir = "";
  traits.min_log_level = 2;
  api->setup(&traits);
  api->initialize(&traits);
  if (api->start_maintenance(true)) api->join_maintenance_thread();
  auto session = api->create_session();
  Cleanup cleanup{api, session};
  if (!session || !api->select_schema(session, "luna_pinyin_simp") ||
      !api->get_option(session, "zh_simp")) return 3;

  for (std::string code; std::getline(std::cin, code);) {
    if (code.empty() || code.find_first_not_of("abcdefghijklmnopqrstuvwxyz") != std::string::npos)
      return 4;
    api->clear_composition(session);
    api->simulate_key_sequence(session, code.c_str());
    RIME_STRUCT(RimeContext, context);
    if (!api->get_context(session, &context)) return 5;
    const auto& menu = context.menu;
    if (menu.num_candidates && (menu.page_size != 9 || menu.page_no != 0 ||
                                menu.highlighted_candidate_index != 0))
      return 6;
    // A swallowed or auto-committed key is not a single complete conversion.
    const char* raw = api->get_input(session);
    const bool intact = raw && raw == code;
    RIME_STRUCT(RimeCommit, commit);
    const bool committed = api->get_commit(session, &commit);
    if (committed) api->free_commit(&commit);
    for (int i = 0; i < 9; ++i) {
      if (i) std::cout << '\t';
      if (!intact || committed || i >= menu.num_candidates) continue;
      RIME_STRUCT(RimeCandidatePreview, preview);
      if ((i && !api->highlight_candidate(session, i)) ||
          !api->get_candidate_preview(session, &preview))
        return 7;
      if ((!preview.text_before_selection || !*preview.text_before_selection) &&
          (!preview.text_after_selection || !*preview.text_after_selection)) {
        std::cout << menu.candidates[i].text;
      }
      api->free_candidate_preview(&preview);
    }
    std::cout << '\n';
    api->free_context(&context);
  }
}

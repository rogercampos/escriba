Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = true
  config.cache_store = :null_store
  config.action_dispatch.show_exceptions = :rescuable
  config.action_controller.allow_forgery_protection = false
  config.active_support.deprecation = :stderr
  config.action_controller.raise_on_missing_callback_actions = true

  # Without one, Rails writes a random secret to tmp/local_secret.txt on the first
  # request. On a fresh checkout the parallel test workers race to create that file,
  # and one can read it while it is still empty.
  config.secret_key_base = "dummy app test secret"
end

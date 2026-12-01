{ config, lib, ... }:
{
  options = {
    input = lib.mkOption {
      description = "the org's input whose packages.<system>.default is the app's mobilizon";
      type = lib.types.str;
      default = config.name;
      defaultText = lib.literalExpression "name";
    };
    from = lib.mkOption {
      description = "the address mobilizon's mail is from, which its principal sends as";
      type = lib.types.str;
      default = config.principal.mail.address;
      defaultText = lib.literalExpression "principal.mail.address";
    };
    registration-denylist = lib.mkOption {
      description = "the domains whose addresses can't sign up, beside the disposable ones o11n refuses for every mobilizon";
      type = lib.types.listOf (lib.types.strMatching "[a-z0-9.-]+");
      default = [ ];
    };
  };
}

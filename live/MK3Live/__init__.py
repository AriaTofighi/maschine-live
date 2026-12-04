__version__ = "0.3"

def create_instance(c_instance):
    from .surface import HardwareBench
    return HardwareBench(c_instance)
